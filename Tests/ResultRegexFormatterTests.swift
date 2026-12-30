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
