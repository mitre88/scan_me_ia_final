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
    }
}
