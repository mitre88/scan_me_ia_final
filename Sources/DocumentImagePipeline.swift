import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum DocumentImagePipeline {
    static let maxIntakePixelDimension: Int = 3_200
    static let maxUploadPixelDimension: Int = 1_600
    static let preferredUploadBytes: Int = 1_800_000
    static let minVisionPixelDimension: Int = 3

    // CIContext is thread-safe and expensive to construct; disable intermediate caching to cap memory on large photos.
    static let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])

    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var _ciRenderCount: Int = 0

    static var ciRenderCount: Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        return _ciRenderCount
    }

    static func resetCIRenderCount() {
        counterLock.lock()
        _ciRenderCount = 0
        counterLock.unlock()
    }

    private static func recordCIRender() {
        counterLock.lock()
        _ciRenderCount += 1
        counterLock.unlock()
    }

    /// Streams and downsamples an image file using ImageIO without decoding the full-resolution bitmap into memory,
    /// while baking EXIF orientation into upright pixels (.up).
    static func loadDownsampledImage(from url: URL, maxPixelDimension: Int = maxIntakePixelDimension) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        return createThumbnail(from: source, maxPixelDimension: maxPixelDimension)
    }

    /// Streams and downsamples encoded image bytes using ImageIO, baking EXIF orientation upright (.up).
    static func loadDownsampledImage(from data: Data, maxPixelDimension: Int = maxIntakePixelDimension) -> UIImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        return createThumbnail(from: source, maxPixelDimension: maxPixelDimension)
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelDimension: Int) -> UIImage? {
        guard maxPixelDimension >= 1, CGImageSourceGetCount(source) > 0 else {
            return nil
        }

        var maxSourceSide = maxPixelDimension
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if width < 1 || height < 1 {
                return nil
            }
            maxSourceSide = max(width, height)
        }

        let targetSide = max(1, min(maxPixelDimension, maxSourceSide))
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetSide
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
              cgImage.width >= 1,
              cgImage.height >= 1 else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }

    /// Normalizes an in-memory UIImage (e.g. from camera capture) to upright (.up) 8-bit sRGB pixels no larger than maxPixelDimension.
    static func normalizeForIntake(_ image: UIImage, maxPixelDimension: Int = maxIntakePixelDimension) -> UIImage? {
        guard maxPixelDimension >= 1 else { return nil }
        guard let uprightPixels = uprightPixelDimensions(of: image) else {
            return nil
        }

        // Fast path: already upright CGImage within target bounds.
        if let cgImage = image.cgImage,
           image.imageOrientation == .up,
           max(cgImage.width, cgImage.height) <= maxPixelDimension {
            if image.scale == 1.0 {
                return image
            }
            return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
        }

        let maxSide = max(uprightPixels.width, uprightPixels.height)
        let ratio = min(1.0, CGFloat(maxPixelDimension) / CGFloat(max(1, maxSide)))
        let targetWidth = max(1, Int((CGFloat(uprightPixels.width) * ratio).rounded()))
        let targetHeight = max(1, Int((CGFloat(uprightPixels.height) * ratio).rounded()))
        let targetSize = CGSize(width: targetWidth, height: targetHeight)

        return autoreleasepool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            format.preferredRange = .standard
            let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: targetSize))
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            guard let cg = rendered.cgImage, cg.width >= 1, cg.height >= 1 else {
                return nil
            }
            return UIImage(cgImage: cg, scale: 1.0, orientation: .up)
        }
    }

    static func uprightCGImage(from image: UIImage, maxPixelDimension: Int = maxIntakePixelDimension) -> CGImage? {
        if let cg = image.cgImage,
           image.imageOrientation == .up,
           max(cg.width, cg.height) <= maxPixelDimension,
           cg.width >= 1,
           cg.height >= 1 {
            return cg
        }
        return normalizeForIntake(image, maxPixelDimension: maxPixelDimension)?.cgImage
    }

    /// Runs the high-contrast monochrome scan filter using the shared CIContext, baking orientation upright (.up).
    static func renderScannedDocumentCGImage(
        from image: UIImage,
        maxPixelDimension: Int = maxIntakePixelDimension
    ) -> CGImage? {
        guard uprightPixelDimensions(of: image) != nil else { return nil }

        return autoreleasepool {
            let baseCI: CIImage?
            if let cg = image.cgImage {
                baseCI = CIImage(cgImage: cg).oriented(image.cgImagePropertyOrientation)
            } else if let ci = image.ciImage {
                baseCI = ci.oriented(image.cgImagePropertyOrientation)
            } else {
                baseCI = CIImage(image: image)?.oriented(image.cgImagePropertyOrientation)
            }

            guard var working = baseCI else { return nil }
            let extent = working.extent.standardized
            guard !extent.isEmpty, extent.width >= 1, extent.height >= 1, extent.width.isFinite, extent.height.isFinite else {
                return nil
            }

            // Translate non-zero origins (common after EXIF orientation transforms) back to (0, 0).
            if extent.origin != .zero {
                working = working.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            }

            let maxExtentSide = max(working.extent.width, working.extent.height)
            if maxExtentSide > CGFloat(maxPixelDimension) {
                let scale = CGFloat(maxPixelDimension) / maxExtentSide
                working = working.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            guard let monochrome = CIFilter(name: "CIPhotoEffectNoir"),
                  let controls = CIFilter(name: "CIColorControls") else {
                return nil
            }

            monochrome.setValue(working, forKey: kCIInputImageKey)
            guard let monochromeOutput = monochrome.outputImage else { return nil }

            controls.setValue(monochromeOutput, forKey: kCIInputImageKey)
            controls.setValue(1.18, forKey: kCIInputContrastKey)
            controls.setValue(0.02, forKey: kCIInputBrightnessKey)
            controls.setValue(0.0, forKey: kCIInputSaturationKey)

            guard let output = controls.outputImage else { return nil }
            let outExtent = output.extent.standardized
            let targetRect = CGRect(
                x: outExtent.origin.x.rounded(.down),
                y: outExtent.origin.y.rounded(.down),
                width: max(1, outExtent.width.rounded()),
                height: max(1, outExtent.height.rounded())
            )
            recordCIRender()
            return ciContext.createCGImage(output, from: targetRect)
        }
    }

    static func scannedDocumentImage(from image: UIImage) -> UIImage? {
        guard let cgImage = renderScannedDocumentCGImage(from: image) else { return nil }
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }

    /// Resizes upright to 1600 px max side and encodes JPEG via ImageIO off the main thread.
    static func prepareUploadJPEGData(
        from image: UIImage,
        maxDimension: Int = maxUploadPixelDimension,
        preferredBytes: Int = preferredUploadBytes
    ) -> Data? {
        return autoreleasepool {
            guard let cgImage = uprightCGImage(from: image, maxPixelDimension: maxDimension) else {
                return nil
            }
            var smallest: Data?
            for quality in [0.82, 0.72, 0.62, 0.52] {
                if Task.isCancelled { return nil }
                guard let encoded = encodeJPEGData(from: cgImage, quality: quality) else { continue }
                if encoded.count <= preferredBytes {
                    return encoded
                }
                smallest = encoded
            }
            return smallest
        }
    }

    static func encodeJPEGData(from cgImage: CGImage, quality: Double) -> Data? {
        autoreleasepool {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality
            ]
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }

    static func encodePNGData(from cgImage: CGImage) -> Data? {
        autoreleasepool {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            CGImageDestinationAddImage(destination, cgImage, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }

    static func encodePDFData(from cgImage: CGImage) -> Data? {
        autoreleasepool {
            let width = max(1, cgImage.width)
            let height = max(1, cgImage.height)
            var mediaBox = CGRect(x: 0, y: 0, width: width, height: height)
            let data = NSMutableData()
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
                return nil
            }
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(mediaBox)
            context.draw(cgImage, in: mediaBox)
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }
    }

    static func uprightPixelDimensions(of image: UIImage) -> (width: Int, height: Int)? {
        let rawWidth: Int
        let rawHeight: Int
        if let cg = image.cgImage {
            rawWidth = cg.width
            rawHeight = cg.height
        } else if let ci = image.ciImage {
            let ext = ci.extent.standardized
            guard ext.width.isFinite, ext.height.isFinite else { return nil }
            rawWidth = Int(ext.width.rounded())
            rawHeight = Int(ext.height.rounded())
        } else {
            rawWidth = Int((image.size.width * image.scale).rounded())
            rawHeight = Int((image.size.height * image.scale).rounded())
        }
        guard rawWidth >= 1, rawHeight >= 1 else { return nil }

        switch image.imageOrientation {
        case .left, .right, .leftMirrored, .rightMirrored:
            return (width: rawHeight, height: rawWidth)
        default:
            return (width: rawWidth, height: rawHeight)
        }
    }
}

extension UIImage {
    var cgImagePropertyOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
