import Foundation
import Testing
@testable import ScanMeIA

struct ResultRegexFormatterTests {
    @Test func showsTheFullTextFromTheServer() throws {
        let text = "CONTRATO\n\nPrimera. Renta: $8,750.00\nLeche | 2 | 57.00"
        let json = #"{"document_type":"contract","language":"es","full_name":null,"raw_text":"CONTRATO\n\nPrimera. Renta: $8,750.00\nLeche | 2 | 57.00"}"#
        let result = ResultRegexFormatter.present(from: json)

        #expect(result.fields.map(\.id) == ["document_type", "language", "raw_text"])
        #expect(result.fields.last?.value == text)
        #expect(result.fields.first?.value != "contract")
        #expect(result.copyText.contains(text))
    }

    @Test func edgeCellsSurviveCloudLocalCopyAndTXT() throws {
        let samples: [[[String]]] = [
            [["", "1", "46.90", "46.90"], ["Pan", "1", "46.90", ""]],
            [["Producto", "Cant.", "Precio", "Importe"], ["", "2", "28.50", "57.00"], ["Café", "1", "189.00", ""]],
            [["", "1", "1,189.00", "1,189.00"], ["Pan A|B", "", "46.90", "46.90"]],
            [["Producto", "Cant.", "Precio", "Importe"], ["", "1", "46.90", ""], ["Pan A|B", "", "1,189.00", "1,189.00"]],
            [["Producto", "Cant.", "Precio", "Importe"], ["Café", "1", "189.00", "189.00"]],
            [["", "1", "74,25 €", "74,25 €"], ["Thé", "1", "11,20 €", ""]]
        ]
        for rows in samples {
            let lines = rows.map { $0.joined(separator: " | ") }
            let original = lines.joined(separator: "\n")
            let fromVision = lines.compactMap { LocalDocumentExtractor.transcriptionLine($0) }
            let local = try LocalDocumentExtractor.documentJSON(from: fromVision.joined(separator: "\n"))
            let document: [String: Any] = [
                "document_type": "receipt", "raw_text": original,
                "fields": ["raw_text": "stale", "full_name": "  Ada  "]
            ]
            let data = try JSONSerialization.data(withJSONObject: document)
            let cloud = String(decoding: data, as: UTF8.self)
            for json in [cloud, local] {
                let result = ResultRegexFormatter.present(from: json)
                #expect(result.transcription == original)
                #expect(ReadingBlock.parse(result.plainText) == [.table(rows)])
                let export = ExportSnapshot(image: nil, json: json)
                #expect(Data(export.copyText.utf8) == Data(original.utf8))
            }
            let details = ResultRegexFormatter.present(from: cloud).details
            #expect(details.first(where: { $0.id == "full_name" })?.value == "Ada")
        }
        #expect(LocalDocumentExtractor.transcriptionLine(" \t ") == nil)
        #expect(throws: LocalExtractionError.noText) {
            _ = try LocalDocumentExtractor.documentJSON(from: " \r\n\t ")
        }
        let blank = ResultRegexFormatter.present(from: #"{"raw_text":"  \n\t "}"#)
        #expect(blank.transcription == nil)
    }

    @Test func emptyInputHasNoFields() {
        #expect(ResultRegexFormatter.present(from: "  ").fields.isEmpty)
        #expect(ResultRegexFormatter.present(from: "} texto {").plainText == "} texto {")
    }

    @Test func textExportDoesNotRepeatAmountsFromNotes() {
        let json = #"{"raw_text":"TOTAL MXN 320.10","notes":"Total de MXN 320.10"}"#
        let result = ResultRegexFormatter.present(from: json)
        #expect(result.plainText == "TOTAL MXN 320.10")
        #expect(ExportSnapshot(image: nil, json: json).copyText == result.plainText)
        #expect(ExportSnapshot(image: nil, json: #"{"date":"2026"}"#).copyText.contains("2026"))
    }
}

struct ReadingBlockTests {
    @Test func separatesTablesWithoutLosingParagraphsOrEmptyCells() {
        let input = "A|B\r\n\r\nCabecera\nCafé | 2 | $5\nPan |  | $3\nTotal\nIVA | $1"
        #expect(ReadingBlock.parse(input) == [
            .text("A|B\n\nCabecera"),
            .table([["Café", "2", "$5"], ["Pan", "", "$3"]]),
            .text("Total"), .table([["IVA", "$1"]])
        ])
    }

    @Test func readingAndCopyingKeepTheOriginalText() {
        let result = ResultRegexFormatter.present(from: #"{"fields":{"date":"2026"},"raw_text":"A | B\n1 | 2"}"#)
        #expect(result.transcription == "A | B\n1 | 2")
        #expect(result.details.map(\.id) == ["date"])
        #expect(result.copyText.contains("A | B\n1 | 2"))
        #expect(ResultRegexFormatter.present(from: "Plain text").transcription == "Plain text")
        #expect(ResultRegexFormatter.present(from: #"{"date":"2026"}"#).transcription == nil)
    }
}

struct LocalReceiptRowsTests {
    typealias Fragment = LocalReceiptRows.Fragment

    @Test func associateByGeometryAndKeepUnreadQuantityEmpty() throws {
        // Independent column-major observations, including a run of identical prices.
        let rows = [
            ["Producto", "Cant.", "Precio", "Importe"],
            ["Café molido", "", "189.00", "189.00"],
            ["Pan de caja", "2", "46.90", "93.80"],
            ["Jitomate", "0.850", "32.00", "27.20"]
        ]
        for slope: CGFloat in [-0.07, 0, 0.07] {
            var parts: [Fragment] = []
            for column in [0, 2, 1, 3] {
                for row in rows.indices where !rows[row][column].isEmpty {
                    let x: CGFloat = [0.18, 0.51, 0.65, 0.78][column]
                    let w: CGFloat = column == 0 ? 0.22 : 0.07
                    let y = 0.74 - CGFloat(row) * 0.024 + slope * (x + w / 2)
                    let bounds = CGRect(x: x, y: y, width: w, height: 0.016)
                    parts.append(Fragment(text: rows[row][column], bounds: bounds))
                }
            }
            let expected = rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
            for input in [parts, Array(parts.reversed())] {
                let text = LocalReceiptRows.transcript(input)
                let local = try LocalDocumentExtractor.documentJSON(from: text)
                let copy = ResultRegexFormatter.present(from: local).plainText
                #expect(copy == expected)
                #expect(ReadingBlock.parse(copy) == [.table(rows)])
                #expect(ExportSnapshot(image: nil, json: local).copyText == copy)
            }

            let doubleAmount = parts.filter { $0.text != "27.20" }.map {
                $0.text == "93.80" ? Fragment(text: "93.80 27.20", bounds: $0.bounds) : $0
            }
            let delimiter = parts.map {
                $0.text == "Jitomate" ? Fragment(text: "Jitomate |", bounds: $0.bounds) : $0
            }
            let spanning = parts.filter { $0.text != "27.20" }.map { item -> Fragment in
                guard item.text == "93.80" else { return item }
                let box = item.bounds
                let tall = CGRect(x: box.minX, y: box.midY - 0.030, width: box.width, height: 0.050)
                return Fragment(text: "27.20", bounds: tall)
            }
            for ambiguous in [doubleAmount, delimiter, spanning] {
                #expect(LocalReceiptRows.transcript(ambiguous) == ambiguous.map(\.text).joined(separator: "\n"))
            }
            for value in ["$1,189.00", "1.189,00 €", "10,00 €", "-12.50"] {
                let replacement = parts.map {
                    $0.text == "93.80" ? Fragment(text: value, bounds: $0.bounds) : $0
                }
                #expect(LocalReceiptRows.transcript(replacement) == expected.replacingOccurrences(of: "93.80", with: value))
            }

            let unknown = Fragment(text: "65.00", bounds: CGRect(x: 0.78, y: 0.644 + slope * 0.815, width: 0.07, height: 0.016))
            let orphan = parts + [unknown]
            #expect(LocalReceiptRows.transcript(orphan) == orphan.map(\.text).joined(separator: "\n"))

            let overlap = Fragment(text: "1.00", bounds: try #require(parts.last).bounds)
            let conflict = parts + [overlap]
            #expect(LocalReceiptRows.transcript(conflict) == conflict.map(\.text).joined(separator: "\n"))
        }
    }

    @Test func keepProseAndPreformattedLines() {
        let lines = ["Cuenta de prueba", "1 | 2 | 3", "Precio", "Total", "La calle 9", "", "Artículo",
                     "Recibo de ejemplo", "0,850", "2", "Solo consta un importe.", "45,70"]
        let parts = lines.enumerated().map { i, line in
            Fragment(text: line, bounds: CGRect(x: 0.1, y: 0.9 - CGFloat(i) * 0.04, width: 0.4, height: 0.025))
        }
        #expect(LocalReceiptRows.transcript(parts) == lines.joined(separator: "\n"))
    }
}

struct LocalQuantityTests {
    typealias Fragment = LocalReceiptRows.Fragment

    @Test func requireLocalEvidenceForMissingCells() {
        let original = [
            ["Producto", "Cant.", "Precio", "Importe"],
            ["Pan", "2", "1,00", "2,00"],
            ["Café", "", "3,50", "3,50"],
            ["Leche", "1", "9,00", "9,00"]
        ]
        func sample(_ rows: [[String]]) -> [Fragment] {
            rows.enumerated().flatMap { i, row in
                row.enumerated().compactMap { j, text -> Fragment? in
                    guard !text.isEmpty else { return nil }
                    let left: CGFloat = [0.10, 0.44, 0.62, 0.81][j]
                    let width: CGFloat = j == 1 ? 0.05 : 0.08
                    let box = CGRect(x: left, y: 0.7 - 0.032 * CGFloat(i), width: width, height: 0.019)
                    return Fragment(text: text, bounds: box)
                }
            }
        }
        func replay(_ values: [[String]], y: CGFloat = 0, x: CGFloat = 0, confidence: Float = 1,
                    anchor: Bool = true, rows: [[String]]? = nil) -> String {
            var iteration = 0
            return LocalReceiptRows.transcript(sample(rows ?? original)) { region in
                defer { iteration += 1 }
                func hit(_ text: String, row: Int, dx: CGFloat, dy: CGFloat, score: Float) -> Fragment {
                    let rect = CGRect(x: (0.44 + dx - region.minX) / region.width,
                                      y: (0.70 + dy - CGFloat(row) * 0.032 - region.minY) / region.height,
                                      width: 0.05 / region.width, height: 0.019 / region.height)
                    return Fragment(text: text, bounds: rect, confidence: score)
                }
                var observed: [Fragment] = []
                if anchor { observed.append(hit("2", row: 1, dx: 0, dy: 0, score: 1)) }
                if iteration < values.count {
                    observed += values[iteration].map { hit($0, row: 2, dx: x, dy: y, score: confidence) }
                }
                return observed
            }
        }
        func table(_ input: [[String]]) -> String {
            input.map { $0.joined(separator: " | ") }.joined(separator: "\n")
        }
        let empty = table(original)
        for value in ["0", "1", "2", "7", "13", "0,850", "0.720"] {
            var expected = original
            expected[2][1] = value
            let result = replay([[value], [], [value]])
            #expect(result == table(expected))
        }
        let repeated = [["1"], ["1"]]
        #expect(replay([]) == empty)
        #expect(replay([["1"]]) == empty)
        #expect(replay([["1"], ["2"], ["1"]]) == empty)
        #expect(replay([["1", "2"], ["1"], ["1"]]) == empty)
        #expect(replay(repeated, confidence: 0.49) == empty)
        #expect(replay(repeated, anchor: false) == empty)
        #expect(replay(repeated, x: 0.18) == empty)
        #expect(replay(repeated, y: 0.016) == empty)
        #expect(replay(repeated, y: 0.032) == empty)
        for invalid in ["", "I", "-1", "1 2", "3,50 €", "1|", "00000", "5.9999"] {
            #expect(replay([[invalid], [invalid]]) == empty)
        }
        var complete = original
        complete[2][1] = "77"
        #expect(replay(repeated, rows: complete) == table(complete))
        let parts = sample(original)
        let ambiguous = parts + [Fragment(text: "45", bounds: parts[6].bounds)]
        var invoked = false
        let raw = LocalReceiptRows.transcript(ambiguous) { _ in invoked = true; return [] }
        #expect(!invoked)
        #expect(raw == ambiguous.map(\.text).joined(separator: "\n"))
    }

    @Test func headerNormalizationIgnoresMediumConfidenceWithoutRelaxingRows() {
        #expect(ReceiptColumnReader.normalizeAbbreviation("Cant .") == "Cant.")
        #expect(ReceiptColumnReader.normalizeAbbreviation("Qty .") == "Qty.")
        #expect(ReceiptColumnReader.normalizeAbbreviation("1 .") == "1 .")
        #expect(ReceiptColumnReader.normalizeAbbreviation(" .") == " .")
        #expect(ReceiptColumnReader.normalizeAbbreviation("Cant. total") == "Cant. total")

        let noisyHeader = [
            ["Producto", "Cant •", "Precio", "Importe"],
            ["Pan", "2", "1,00", "2,00"],
            ["Café", "", "3,50", "3,50"],
            ["Leche", "1", "9,00", "9,00"]
        ]
        let parts = noisyHeader.enumerated().flatMap { i, row in
            row.enumerated().compactMap { j, text -> Fragment? in
                guard !text.isEmpty else { return nil }
                let left: CGFloat = [0.10, 0.44, 0.62, 0.81][j]
                let width: CGFloat = j == 1 ? 0.05 : 0.08
                let box = CGRect(x: left, y: 0.7 - 0.032 * CGFloat(i), width: width, height: 0.019)
                return Fragment(text: text, bounds: box)
            }
        }
        func hit(_ region: CGRect, _ text: String, row: Int, score: Float) -> Fragment {
            let rect = CGRect(x: (0.44 - region.minX) / region.width,
                              y: (0.70 - CGFloat(row) * 0.032 - region.minY) / region.height,
                              width: 0.05 / region.width, height: 0.019 / region.height)
            return Fragment(text: text, bounds: rect, confidence: score)
        }

        // Conflict-free medium confidence (0.60) on header row does not poison high-confidence reads.
        // Medium confidence (0.60) on data row (row 2) still marks it ambiguous and leaves it empty.
        var pass = 0
        let result = LocalReceiptRows.transcript(parts) { region in
            defer { pass += 1 }
            let headerConf: Float = pass == 1 ? 0.60 : 1.0
            let headerText = ReceiptColumnReader.normalizeAbbreviation(pass == 1 ? "Cant ." : "Cant.")
            let qtyConf: Float = pass == 1 ? 0.60 : 1.0
            return [hit(region, headerText, row: 0, score: headerConf),
                    hit(region, "2", row: 1, score: 1.0),
                    hit(region, "1", row: 2, score: qtyConf)]
        }
        let rows = ReadingBlock.parse(result).compactMap { block -> [[String]]? in
            if case .table(let cells) = block { return cells }
            return nil
        }.first
        #expect(rows?[0][1] == "Cant.")
        #expect(rows?[2][1] == "")

        // True low-confidence conflict (0.0) on header still leaves header untouched.
        pass = 0
        let conflicted = LocalReceiptRows.transcript(parts) { region in
            defer { pass += 1 }
            let headerConf: Float = pass == 1 ? 0.0 : 1.0
            return [hit(region, "Cant.", row: 0, score: headerConf),
                    hit(region, "2", row: 1, score: 1.0)]
        }
        let conflictedRows = ReadingBlock.parse(conflicted).compactMap { block -> [[String]]? in
            if case .table(let cells) = block { return cells }
            return nil
        }.first
        #expect(conflictedRows?[0][1] == "Cant •")
    }

    @Test func localJSONOmitsConfidenceAndUsesWholeWordDNI() throws {
        let json = try LocalDocumentExtractor.documentJSON(from: "Meeting at midnight\nAgenda item 1")
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["confidence"] == nil)
        #expect(object["document_type"] as? String == "unknown")

        let idJSON = try LocalDocumentExtractor.documentJSON(from: "DNI 12345678A\nNombre: Ada")
        let idObject = try #require(JSONSerialization.jsonObject(with: Data(idJSON.utf8)) as? [String: Any])
        #expect(idObject["confidence"] == nil)
        #expect(idObject["document_type"] as? String == "identity_document")
    }

    @Test @MainActor func localNoticeMarksUnreadCellsInExportTextWithoutBreakingRaw() async throws {
        let rawText = "Producto | Cant. | Precio | Importe\nCafé molido 454 g |  | 189.00 | 189.00\nA|B prose line"
        let json = try LocalDocumentExtractor.documentJSON(from: rawText)
        let notice = "Leído en tu iPhone. Compara las cifras con el original."

        let rawSnap = ExportSnapshot(image: nil, json: json)
        #expect(rawSnap.copyText == rawText)
        #expect(rawSnap.exportText == rawText)

        let replaced = ReadingBlock.replacingUnreadCells(in: rawText, mark: "[sin leer]")
        #expect(replaced == "Producto | Cant. | Precio | Importe\nCafé molido 454 g | [sin leer] | 189.00 | 189.00\nA|B prose line")

        let localSnap = ExportSnapshot(image: nil, json: json, notice: notice, unreadMark: "[sin leer]")
        #expect(localSnap.copyText == rawText)
        #expect(localSnap.exportText == replaced + "\n\n" + notice)

        let store = ExportArtifactStore.shared
        let url = try await store.exportFileURL(for: .txt, snapshot: localSnap)
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved == localSnap.exportText)
        await store.purgeAllTemporaryFiles()
    }
}
