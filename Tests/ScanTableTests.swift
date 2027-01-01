import PDFKit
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
        let text = try Self.drawnText(ScanTable(rows: Self.rows), size: size, width: width)
        for (amount, times) in ["28.50": 1, "57.00": 1, "46.90": 2, "32.00": 1, "27.20": 1, "189.00": 2] {
            #expect(text.components(separatedBy: amount).count - 1 == times, "\(amount) at \(size), \(width) pt: \(text)")
        }
    }

    private static func drawnText(_ table: ScanTable, size: DynamicTypeSize, width: CGFloat) throws -> String {
        let renderer = ImageRenderer(content: table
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
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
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
        #expect(ScanTable.line(["Café", "", "189.00", "189.00"], column: 1, header: Self.rows[0], unreadMark: "[sin leer]") == "Cant.: [sin leer]")
        #expect(ScanTable.line(["Café", ""], column: 1, header: nil, unreadMark: "[sin leer]") == "[sin leer]")
    }

    /// Reads the drawn table in both layouts: stacked at 300 pt and grid at 700 pt.
    @Test(arguments: [true, false], [300, 700] as [CGFloat])
    func marksEmptyCellsOnlyInLocalResults(local: Bool, width: CGFloat) throws {
        let rows = [["Concepto", "Cargo", "Abono"], ["Renta", "8750.00", ""], ["Pago", "", "9000.00"]]
        let text = try Self.drawnText(ScanTable(rows: rows, marksUnread: local), size: .large, width: width)
        let mark = L10n.t("table.cell.unread").trimmingCharacters(in: .punctuationCharacters)
        #expect(text.contains("8750.00") && text.contains("9000.00"), "\(text)")
        #expect(text.localizedCaseInsensitiveContains(mark) == local, "\(width) pt: \(text)")
    }

    @Test
    func localPDFIsOnlyThePhoto() async throws {
        let size = CGSize(width: 400, height: 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let notice = "Leído en tu iPhone. Compara las cifras con el original."
        let json = try LocalDocumentExtractor.documentJSON(from: "Producto | Cant.\nCafé | ")
        let snapshot = ExportSnapshot(image: photo, json: json, notice: notice, unreadMark: "[sin leer]")
        #expect(snapshot.exportText.hasSuffix(notice))
        let url = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: snapshot)
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        #expect(document.pageCount == 1)
        #expect(page.bounds(for: .mediaBox).size == size)
        #expect((page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
    }
}
