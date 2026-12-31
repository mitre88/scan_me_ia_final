import Foundation

struct PresentedResultField: Identifiable {
    let id: String
    let label: String
    let value: String
}

struct PresentedScanResult {
    let fields: [PresentedResultField]
    let copyText: String
}

enum ResultRegexFormatter {
    static func present(from raw: String) -> PresentedScanResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PresentedScanResult(fields: [], copyText: "")
        }

        if let object = parseJSONObject(from: trimmed) {
            let fields = makeFields(from: object)
            let copyText = fields
                .map { "\($0.label): \($0.value)" }
                .joined(separator: "\n")
            return PresentedScanResult(fields: fields, copyText: copyText)
        }

        let fallback = PresentedResultField(
            id: "raw_text",
            label: L10n.t("result.field.raw_text"),
            value: trimmed
        )
        return PresentedScanResult(fields: [fallback], copyText: trimmed)
    }

    private static func parseJSONObject(from text: String) -> [String: Any]? {
        let candidate: String
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            candidate = String(text[start ... end])
        } else {
            candidate = text
        }

        guard let data = candidate.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static func makeFields(from object: [String: Any]) -> [PresentedResultField] {
        var values = flattenedValues(from: object)

        if let text = values["text"], values["raw_text"] == nil {
            values["raw_text"] = text
        }

        let orderedKeys = [
            "document_type",
            "language",
            "full_name",
            "id_number",
            "date",
            "address",
            "email",
            "phone",
            "notes",
            "raw_text"
        ]

        var fields: [PresentedResultField] = []
        for key in orderedKeys {
            guard let value = values[key], !value.isEmpty else { continue }
            fields.append(
                PresentedResultField(
                    id: key,
                    label: label(for: key),
                    value: displayValue(for: key, value: value)
                )
            )
        }

        if fields.isEmpty {
            for (key, value) in values.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
                fields.append(
                    PresentedResultField(
                        id: key,
                        label: label(for: key),
                        value: displayValue(for: key, value: value)
                    )
                )
            }
        }

        return fields
    }

    private static func flattenedValues(from object: [String: Any]) -> [String: String] {
        var values: [String: String] = [:]

        // Load legacy fields first so they never override a top-level transcription.
        if let nested = object["fields"] as? [String: Any] {
            for (key, value) in nested {
                values[key] = fieldValue(value, key: key)
            }
        }
        for (key, value) in object where key != "fields" {
            if let string = fieldValue(value, key: key) {
                values[key] = string
            }
        }
        return values
    }

    private static func fieldValue(_ value: Any, key: String) -> String? {
        if (key == "raw_text" || key == "text"), let text = value as? String {
            // Check emptiness without stripping the spaces in a " | " delimiter.
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        return stringValue(from: value)
    }

    private static func stringValue(from value: Any) -> String? {
        switch value {
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber:
            return number.stringValue
        case is NSNull:
            return nil
        case let array as [Any]:
            let strings = array.compactMap(stringValue(from:))
            return strings.isEmpty ? nil : strings.joined(separator: ", ")
        default:
            return nil
        }
    }

    private static func label(for key: String) -> String {
        let localized = L10n.t("result.field.\(key)")
        if localized != "result.field.\(key)" {
            return localized
        }
        return key
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }

    private static func displayValue(for key: String, value: String) -> String {
        if key == "document_type" {
            let normalized = value.lowercased()
            switch normalized {
            case "invoice":
                return L10n.t("result.value.document_type.invoice")
            case "receipt":
                return L10n.t("result.value.document_type.receipt")
            case "identity_document":
                return L10n.t("result.value.document_type.identity")
            case "contract", "letter", "form", "note", "other":
                return L10n.t("result.value.document_type.\(normalized)")
            default:
                return L10n.t("result.value.document_type.unknown")
            }
        }
        if key == "language" {
            let locale = Locale(identifier: L10n.resolvedLanguageCode)
            return locale.localizedString(forLanguageCode: value)?.capitalized(with: locale) ?? value
        }
        return value
    }
}

extension PresentedScanResult {
    var transcription: String? { fields.first { $0.id == "raw_text" }?.value }
    var plainText: String { transcription ?? copyText }
    var details: [PresentedResultField] { fields.filter { $0.id != "raw_text" } }
}

enum ReadingBlock: Equatable {
    case text(String)
    case table([[String]])

    /// Keep prose, blank lines and empty cells. Only the server's spaced
    /// delimiter denotes a column, so expressions like A|B remain intact.
    static func parse(_ text: String) -> [ReadingBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [ReadingBlock] = []
        var prose: [String] = []
        var rows: [[String]] = []
        func finishText() {
            guard !prose.isEmpty else { return }
            blocks.append(.text(prose.joined(separator: "\n")))
            prose.removeAll()
        }
        func finishTable() {
            guard !rows.isEmpty else { return }
            blocks.append(.table(rows))
            rows.removeAll()
        }
        for line in lines {
            let cells = line.components(separatedBy: " | ")
            if cells.count > 1 {
                finishText()
                rows.append(cells.map { $0.trimmingCharacters(in: .whitespaces) })
            } else {
                finishTable()
                prose.append(line)
            }
        }
        finishText()
        finishTable()
        return blocks
    }

    /// Only for text read on the iPhone. In a cloud result an empty cell is blank on paper.
    static func replacingUnreadCells(in text: String, mark: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { line in
            let cells = line.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count > 1 else { return line }
            return cells.map { $0.isEmpty ? mark : $0 }.joined(separator: " | ")
        }
        .joined(separator: "\n")
    }
}
