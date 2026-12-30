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
