import UIKit
import Testing
@testable import ScanMeIA

struct CropGeometryTests {
    @Test func letterboxingAndFolding() {
        let size = CGSize(width: 200, height: 400)
        let cover = CropGeometry.aspectFit(size, in: CGSize(width: 300, height: 400))
        let inner = CropGeometry.aspectFit(size, in: CGSize(width: 800, height: 600))
        let selection = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
        #expect(CropGeometry.frame(selection, in: cover) == CGRect(x: 100, y: 200, width: 100, height: 100))
        #expect(CropGeometry.frame(selection, in: inner) == CGRect(x: 325, y: 300, width: 150, height: 150))
        let wide = CropGeometry.aspectFit(CGSize(width: 800, height: 400), in: size)
        #expect(wide == CGRect(x: 0, y: 150, width: 200, height: 100))
    }

    @Test func foldedSelectionKeepsAllFourCornersAndItsCenter() {
        let sizes: [(CGFloat, CGFloat)] = [(16, 20), (20, 44), (44, 44), (120, 18), (17, 140), (100, 92), (240, 360)]
        for (width, height) in sizes {
            let rect = CGRect(x: 32, y: 48, width: width, height: height)
            for corner in CropGeometry.Handle.allCases where corner != .move {
                let point = corner.point(in: rect)
                #expect(CropGeometry.handle(at: point, in: rect) == corner)
            }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            #expect(CropGeometry.handle(at: center, in: rect) == .move)
            let outside = CGPoint(x: rect.maxX + 23, y: rect.maxY + 23)
            #expect(CropGeometry.handle(at: outside, in: rect) == nil)
        }
        #expect(CropGeometry.handle(at: .zero, in: .zero) == nil)
    }

    @Test func translationIsRelativeToGestureStartAndBounded() {
        let size = CGSize(width: 400, height: 400)
        let start = CropGeometry.drag(CropGeometry.whole, handle: .topLeft,
                                      by: CGSize(width: 100, height: 100), in: size)
        let moved = CropGeometry.drag(start, handle: .move, by: CGSize(width: -50, height: 20), in: size)
        #expect(moved == CGRect(x: 0.125, y: 0.25, width: 0.75, height: 0.75))
        let small = CropGeometry.drag(start, handle: .bottomRight, by: CGSize(width: -500, height: -500), in: size)
        #expect(abs(small.width * size.width - 44) < 0.001)
        #expect(abs(small.height * size.height - 44) < 0.001)
    }

    @Test(arguments: [UIImage.Orientation.up, .down, .right, .left, .upMirrored,
                      .downMirrored, .rightMirrored, .leftMirrored])
    func matchesUprightPreview(_ orientation: UIImage.Orientation) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let source = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40), format: format).image { c in
            UIColor.red.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
            UIColor.blue.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let photo = UIImage(cgImage: try #require(source.cgImage), scale: 3, orientation: orientation)
        let preview = UIGraphicsImageRenderer(size: photo.size, format: format).image { _ in
            photo.draw(in: CGRect(origin: .zero, size: photo.size))
        }
        for x: CGFloat in [0, 0.5] {
            for y: CGFloat in [0, 0.5] {
                let quadrant = CGRect(x: x, y: y, width: 0.5, height: 0.5)
                let output = try #require(CropGeometry.crop(photo, selection: quadrant))
                let expected = try #require(CropGeometry.crop(preview, selection: quadrant))
                #expect(output.scale == 3)
                #expect(output.imageOrientation == .up)
                #expect(output.size.width == photo.size.width / 2)
                #expect(output.size.height == photo.size.height / 2)
                #expect(output.pngData() == expected.pngData())
            }
        }
    }
}
