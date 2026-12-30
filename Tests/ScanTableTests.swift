import SwiftUI
import Testing
import UIKit
import Vision
@testable import ScanMeIA

@Suite(.serialized)
@MainActor
struct ScanTableTests {
    private static let rows = [
        ["Producto", "Cant.", "Precio", "Importe"],
        ["Leche entera 1 L", "2", "28.50", "57.00"],
        ["Pan de caja integral", "1", "46.90", "46.90"],
        ["Jitomate saladet kg", "0.850", "32.00", "27.20"],
        ["Café molido 454 g", "1", "189.00", "189.00"]
    ]

    /// Reads the drawn picture, so a clipped or shortened amount fails.
    /// 300 pt is narrower than the space on the closed iPhone Duo.
    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5], [300, 400] as [CGFloat])
    func everyAmountIsDrawnInFull(size: DynamicTypeSize, width: CGFloat) throws {
        let renderer = ImageRenderer(content: ScanTable(rows: Self.rows)
            .frame(width: width, alignment: .leading)
            .clipped()
            .padding(20)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, size))
        renderer.scale = 3
        let image = try #require(renderer.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0
        try VNImageRequestHandler(cgImage: image).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        for (amount, times) in ["28.50": 1, "57.00": 1, "46.90": 2, "32.00": 1, "27.20": 1, "189.00": 2] {
            #expect(text.components(separatedBy: amount).count - 1 == times, "\(amount) at \(size), \(width) pt: \(text)")
        }
    }

    @Test
    func namesValuesOnlyWhenTheFirstRowIsAHeader() {
        #expect(ScanTable.header(of: Self.rows) == Self.rows[0])
        #expect(ScanTable.header(of: [["Renta", "8750"], ["Agua", "300"]]) == nil)
        #expect(ScanTable.header(of: [["María", "Xalapa"], ["Alicia", "Puebla"]]) == nil)
        #expect(ScanTable.header(of: [["Cable", "Rojo"], ["Lote 1"]]) == nil)
        #expect(ScanTable.line(Self.rows[1], column: 0, header: Self.rows[0]) == "Producto: Leche entera 1 L")
        #expect(ScanTable.line(Self.rows[1], column: 2, header: Self.rows[0]) == "Precio: 28.50")
        #expect(ScanTable.line(["Renta", "8750"], column: 1, header: nil) == "8750")
    }
}
