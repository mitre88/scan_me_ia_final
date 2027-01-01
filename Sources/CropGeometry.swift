import UIKit

/// Selection coordinates refer to the upright photo, excluding letterboxing.
struct CropGeometry {
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, move
        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: left ? rect.minX : rect.maxX, y: top ? rect.minY : rect.maxY)
        }
    }

    static func aspectFit(_ image: CGSize, in size: CGSize) -> CGRect {
        guard min(image.width, image.height, size.width, size.height) > 0 else { return .zero }
        let factor = min(size.width / image.width, size.height / image.height)
        let width = image.width * factor
        let height = image.height * factor
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                      width: width, height: height)
    }

    static func frame(_ selection: CGRect, in photo: CGRect) -> CGRect {
        CGRect(x: photo.minX + selection.minX * photo.width,
               y: photo.minY + selection.minY * photo.height,
               width: selection.width * photo.width, height: selection.height * photo.height)
    }

    /// A fold can shrink a selection until multiple 44 pt corner targets overlap.
    static func handle(at point: CGPoint, in rect: CGRect) -> Handle? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        var closest: Handle?
        var distance = CGFloat.infinity
        for handle in Handle.allCases where handle != .move {
            let corner = handle.point(in: rect)
            let dx = point.x - corner.x
            let dy = point.y - corner.y
            guard abs(dx) <= 22, abs(dy) <= 22 else { continue }
            let squared = dx * dx + dy * dy
            if squared < distance {
                distance = squared
                closest = handle
            }
        }
        guard let closest else { return rect.contains(point) ? .move : nil }
        // Keep the centre draggable even if the corner targets cover the entire frame.
        if rect.contains(point), max(rect.width, rect.height) <= 44 {
            let dx = point.x - rect.midX
            let dy = point.y - rect.midY
            if dx * dx + dy * dy < distance { return .move }
        }
        return closest
    }

    static func drag(_ start: CGRect, handle: Handle, by delta: CGSize, in photo: CGSize) -> CGRect {
        guard min(photo.width, photo.height) > 0 else { return start }
        let dx = delta.width / photo.width
        let dy = delta.height / photo.height
        if handle == .move {
            return start.offsetBy(dx: max(-start.minX, min(dx, 1 - start.maxX)),
                                  dy: max(-start.minY, min(dy, 1 - start.maxY)))
        }
        // A fold may make the existing selection smaller than a touch target.
        let w = min(start.width, 44 / photo.width)
        let h = min(start.height, 44 / photo.height)
        let x = handle.left ? max(0, min(start.minX + dx, start.maxX - w)) : start.minX
        let y = handle.top ? max(0, min(start.minY + dy, start.maxY - h)) : start.minY
        let right = handle.left ? start.maxX : min(1, max(x + w, start.maxX + dx))
        let bottom = handle.top ? start.maxY : min(1, max(y + h, start.maxY + dy))
        return CGRect(x: x, y: y, width: right - x, height: bottom - y)
    }

    static func crop(_ image: UIImage, selection: CGRect) -> UIImage? {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let bounds = CGRect(origin: .zero, size: pixelSize)
        let pixels = frame(selection, in: bounds).intersection(bounds).integral
        guard !pixels.isEmpty else { return nil }
        if image.imageOrientation == .up, let cg = image.cgImage {
            if pixels == bounds { return image }
            guard let part = cg.cropping(to: pixels) else { return nil }
            return UIImage(cgImage: part, scale: image.scale, orientation: .up)
        }
        // UIImage draws mirrored and rotated inputs upright. Allocate only the output.
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let points = pixels.applying(CGAffineTransform(scaleX: 1 / image.scale, y: 1 / image.scale))
        return UIGraphicsImageRenderer(size: points.size, format: format).image { _ in
            image.draw(at: CGPoint(x: -points.minX, y: -points.minY))
        }
    }
}
