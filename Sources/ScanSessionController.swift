import Foundation
import ImageIO
import OSLog
import UIKit
import Vision

enum LocalExtractionError: Error, Equatable {
    case noText
    case invalidImage
}

/// Thread-safe single-resume bridge for Vision requests that can both invoke completionHandler(error) and throw from perform(_:).
final class OnceVisionContinuationBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var cancelAction: (@Sendable () -> Void)?
    private var cancelled = false
    private(set) var resumeAttempts: Int = 0

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func setCancelAction(_ action: @escaping @Sendable () -> Void) {
        var shouldRunImmediately = false
        lock.lock()
        if cancelled {
            shouldRunImmediately = true
        } else {
            cancelAction = action
        }
        lock.unlock()
        if shouldRunImmediately {
            action()
        }
    }

    func resume(with result: Result<Value, Error>) {
        lock.lock()
        resumeAttempts += 1
        guard let active = continuation else {
            lock.unlock()
            return
        }
        continuation = nil
        cancelAction = nil
        lock.unlock()
        active.resume(with: result)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let action = cancelAction
        cancelAction = nil
        let active = continuation
        continuation = nil
        if active != nil {
            resumeAttempts += 1
        }
        lock.unlock()

        action?()
        active?.resume(throwing: CancellationError())
    }
}

/// Vision can read all products before reading a single price. For a clearly
/// labelled four-column receipt, reconstruct rows from geometry only. Leave
/// other layouts, prose and uncertain readings in Vision's original order.
enum LocalReceiptRows {
    struct Fragment: Sendable {
        let text: String
        let bounds: CGRect  // Vision coordinates, origin at the lower left.
        var confidence: Float = 1
    }

    // If Vision merges two prices, their box has no unique column/row.
    // Accept one decimal or a consistently grouped amount, without parsing
    // or reformatting it. Keep the raw order for unfamiliar formats.
    private static let singleNumber = try? NSRegularExpression(
        pattern: #"^[+-]?(?:[€$£]\h*)?(?:[0-9]+(?:[.,][0-9]+)?|[0-9]{1,3}(?:,[0-9]{3})+\.[0-9]+|[0-9]{1,3}(?:\.[0-9]{3})+,[0-9]+)(?:\h*[€$£])?$"#
    )

    static func transcript(
        _ parts: [Fragment], readColumn: (CGRect) -> [Fragment] = { _ in [] }
    ) -> String {
        func original() -> String { parts.map(\.text).joined(separator: "\n") }
        guard parts.count >= 10, parts.allSatisfy({
            $0.bounds.width > 0 && $0.bounds.height > 0 &&
            !$0.text.contains(" | ") && !$0.text.hasSuffix(" |") && !$0.text.contains(where: \.isNewline)
        }) else { return original() }

        let labels = parts.map { $0.text.lowercased().filter(\.isLetter) }
        let names = parts.indices.filter { ["producto", "article", "item", "product"].contains(labels[$0]) }
        let amounts = parts.indices.filter { ["importe", "total", "montant", "amount"].contains(labels[$0]) &&
            !parts[$0].text.contains(where: \.isNumber) }
        // At most one table and a separate "Total" footer. More candidates
        // leave the layout ambiguous and would multiply whole-document scans.
        guard names.count == 1, let name = names.first,
              (1...2).contains(amounts.count) else { return original() }

        // Project cell centers onto the header baseline. The same normalized
        // coordinate system is used for slope and distances, even on tall photos.
        let heights = parts.map { $0.bounds.height }.sorted()
        let tolerance = heights[(heights.count - 1) / 2] * 0.42
        let origin = parts[name].bounds
        let candidates = amounts.compactMap { amount -> [Int]? in
            let end = parts[amount].bounds
            let dx = end.midX - origin.midX
            guard dx > 0, abs(end.midY - origin.midY) <= 0.24 * dx else { return nil }
            let slope = (end.midY - origin.midY) / dx
            let heads = parts.indices.filter { index in
                let box = parts[index].bounds
                return abs(box.midY - origin.midY - slope * (box.midX - origin.midX)) <= tolerance
            }.sorted { parts[$0].bounds.minX < parts[$1].bounds.minX }
            guard heads.count == 4, heads[0] == name, heads[3] == amount,
                  ["precio", "prix", "price"].contains(labels[heads[2]]),
                  !labels[heads[1]].isEmpty, labels[heads[1]].count <= 10,
                  !parts[heads[1]].text.contains(where: \.isNumber) else { return nil }
            return heads
        }
        guard candidates.count == 1, let header = candidates.first else { return original() }
        let columns = header.map { parts[$0].bounds }
        for pair in zip(columns, columns.dropFirst()) where pair.0.maxX >= pair.1.minX {
            return original()
        }
        let slope = (columns[3].midY - origin.midY) / (columns[3].midX - origin.midX)
        func depth(_ index: Int) -> CGFloat {
            let b = parts[index].bounds
            return origin.midY + slope * (b.midX - origin.midX) - b.midY
        }
        let lower = parts.indices.filter { depth($0) > tolerance }.sorted { depth($0) < depth($1) }
        var used = Set(header)
        var rows = [header.map { parts[$0].text }]
        func medianDepth(_ indices: [Int]) -> CGFloat {
            let values = indices.map(depth).sorted()
            return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        }
        var depths = [medianDepth(header)]
        var previousBand = header
        var previous: CGFloat = 0
        var cursor = 0
        while cursor < lower.count {
            let start = cursor
            let top = depth(lower[start])
            if top - previous > 4.5 * tolerance { break }
            guard top - previous > 1.5 * tolerance else { return original() }
            while cursor < lower.count && depth(lower[cursor]) - top <= tolerance { cursor += 1 }
            let band = lower[start..<cursor]
            // A single footer line, for example a subtotal, stays as plain text.
            if band.count == 1, let only = band.first {
                // An isolated number may be a misplaced cell. Do not retain a
                // partial table in that case, even when the first rows aligned.
                guard parts[only].text.contains(where: \.isLetter) else { return original() }
                break
            }
            guard (3...4).contains(band.count) else { return original() }
            var cells = Array(repeating: "", count: 4)
            for index in band {
                let cell = parts[index]
                // A tall box can cover the centers of two rows. Its midpoint
                // alone is not enough to assign a price to either product.
                guard previousBand.allSatisfy({ above in
                    let radius = max(cell.bounds.height, parts[above].bounds.height) / 2
                    return depth(index) - depth(above) > radius
                }) else { return original() }
                let matches = columns.indices.filter { j in
                    let left = j > 0 ? columns[j].minX - columns[j-1].minX : CGFloat.infinity
                    let right = j < 3 ? columns[j+1].minX - columns[j].minX : CGFloat.infinity
                    return abs(cell.bounds.minX - columns[j].minX) <= 0.38 * min(left, right)
                }
                guard matches.count == 1, let j = matches.first, cells[j].isEmpty else { return original() }
                if j < 3 && cell.bounds.maxX >= columns[j+1].minX { return original() }
                if j > 0 {
                    let token = cell.text.trimmingCharacters(in: .whitespaces)
                    let range = NSRange(token.startIndex..., in: token)
                    guard singleNumber?.firstMatch(in: token, range: range) != nil else { return original() }
                }
                cells[j] = cell.text
                used.insert(index)
            }
            rows.append(cells)
            depths.append(medianDepth(Array(band)))
            previousBand = Array(band)
            previous = depth(lower[cursor - 1])
        }
        guard rows.count >= 3, let first = used.min() else { return original() }
        rereadQuantityColumn(rows: &rows, depths: depths, header: columns, slope: slope, read: readColumn)
        let table = rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
        return parts.indices.compactMap { index in
            if index == first { return table }
            return used.contains(index) ? nil : parts[index].text
        }.joined(separator: "\n")
    }

    // A second opinion is useful only for a well-spaced, already validated
    // table. The reader returns boxes relative to the requested rectangle.
    private static func rereadQuantityColumn(
        rows: inout [[String]], depths: [CGFloat], header: [CGRect],
        slope: CGFloat, read: (CGRect) -> [Fragment]
    ) {
        let missing = rows.indices.dropFirst().filter { rows[$0][1].isEmpty }
        guard !missing.isEmpty, missing.count <= 3, rows.count >= 4,
              rows.count - 1 - missing.count >= 2,
              let last = depths.last, last > 0 else { return }
        let step = (last - depths[0]) / CGFloat(rows.count - 1)
        guard zip(depths, depths.dropFirst()).allSatisfy({
            (0.78 * step ... 1.22 * step).contains($1 - $0)
        }) else { return }
        let x = header[1].minX
        let span = header[2].minX - x
        let baseline = header[0].midY + slope * (x - header[0].midX)
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let targets = [0] + missing
        var readings: [Int: [String]] = [:]
        var ambiguous = Set<Int>()

        // The context around small digits affects detection. Require the
        // same original glyphs in at least two differently framed requests.
        let padding: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.75, 0.85, 1, 1), (0.45, 0.85, 1, 2),
            (0.60, 0.90, 3, 3), (0.30, 0.85, 1.5, 1.5)
        ]
        for (left, right, above, below) in padding {
            let region = CGRect(x: x - left * span, y: baseline - last - below * step,
                                width: (left + right) * span, height: last + (above + below) * step)
            guard whole.contains(region) else { continue }
            var observed: [Int: [Fragment]] = [:]
            for hit in read(region) {
                let box = hit.bounds
                let leftEdge = region.minX + box.minX * region.width
                let centerX = region.minX + box.midX * region.width
                let centerY = region.minY + box.midY * region.height
                let depth = baseline + slope * (centerX - x) - centerY
                guard centerX > x - 0.25 * span, centerX < x + 0.85 * span,
                      let i = depths.indices.min(by: { abs(depths[$0] - depth) < abs(depths[$1] - depth) }),
                      abs(depths[i] - depth) < 0.52 * step else { continue }
                let height = box.height * region.height
                let validGeometry = whole.contains(box) && box.width > 0 &&
                    abs(depths[i] - depth) <= 0.26 * step && height > 0.20 * step && height < 0.96 * step &&
                    abs(leftEdge - x) < 0.20 * span &&
                    region.minX + box.maxX * region.width < x + 0.84 * span
                guard validGeometry else {
                    ambiguous.insert(i)
                    continue
                }
                if hit.confidence < 0.90 {
                    // On the header row only, a single conflict-free medium-confidence
                    // read should not poison agreeing high-confidence reads of the same
                    // header. Data rows (i > 0) stay strictly >= 0.90.
                    if i == 0 && hit.confidence >= 0.50 { continue }
                    ambiguous.insert(i)
                    continue
                }
                observed[i, default: []].append(hit)
            }
            // Confirm registration against an existing data cell. A new
            // reading must never move or replace an existing quantity.
            guard rows.indices.dropFirst().contains(where: { i in
                !rows[i][1].isEmpty && observed[i]?.count == 1 && observed[i]?.first?.text == rows[i][1]
            }) else { continue }
            for i in targets {
                guard let hits = observed[i] else { continue }
                guard hits.count == 1 else { ambiguous.insert(i); continue }
                readings[i, default: []].append(hits[0].text)
            }
        }
        for i in targets {
            guard !ambiguous.contains(i), let values = readings[i], values.count >= 2,
                  let value = values.first, values.allSatisfy({ $0 == value }) else { continue }
            if i == 0 {
                // Only resolve a near-match to a common printed heading.
                let canonical = value.lowercased()
                let original = rows[0][1].lowercased().filter(\.isLetter)
                let letters = canonical.filter(\.isLetter)
                guard ["cant.", "cant", "qté", "qty", "qty.", "quantity", "cantidad", "quantité"].contains(canonical),
                      original.count == letters.count, zip(original, letters).filter({ $0 != $1 }).count <= 1 else { continue }
            } else {
                guard value.range(of: #"^[0-9]{1,4}(?:[.,][0-9]{1,3})?$"#,
                                  options: .regularExpression) != nil else { continue }
            }
            rows[i][1] = value
        }
    }
}

/// An optional, fully on-device pass over the quantity column only.
/// The initial transcription remains usable if a supplemental request fails.
enum ReceiptColumnReader {
    static func normalizeAbbreviation(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(" .") else { return raw }
        let stem = trimmed.dropLast(2).trimmingCharacters(in: .whitespaces)
        guard !stem.isEmpty, stem.allSatisfy(\.isLetter) else { return raw }
        return stem + "."
    }

    static func read(_ region: CGRect, in image: CGImage, orientation: CGImagePropertyOrientation,
                     activate: (VNRequest) -> Bool) -> [LocalReceiptRows.Fragment] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.003
        request.usesLanguageCorrection = false
        // Keep the same numeric alphabet irrespective of the UI language.
        request.recognitionLanguages = ["en-US"]
        request.regionOfInterest = region
        guard activate(request) else { return [] }
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        return (request.results ?? []).compactMap { observation in
            let candidates = observation.topCandidates(2)
            guard let first = candidates.first else { return nil }
            let primary = normalizeAbbreviation(first.string)
            let conflict = candidates.dropFirst().contains {
                $0.confidence >= 0.5 && normalizeAbbreviation($0.string) != primary
            }
            return LocalReceiptRows.Fragment(text: primary, bounds: observation.boundingBox,
                                             confidence: conflict ? 0 : first.confidence)
        }
    }
}

enum LocalDocumentExtractor {
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
        options: [.caseInsensitive]
    )
    private static let phoneRegex = try! NSRegularExpression(
        pattern: #"(?:\b(?:t[ée]l(?:[ée]fono|[ée]phone)?|phone|mobile|celular|móvil)\b\.?[ \t]*:?[ \t]*|(?<!\S)(?=\+))(\+?\(?\d[\d \t().-]{6,24}\d)\b"#,
        options: [.caseInsensitive]
    )
    private static let dateRegex = try! NSRegularExpression(
        pattern: #"\b(?:(?:0?[1-9]|[12]\d|3[01])[/-](?:0?[1-9]|1[0-2])[/-](?:\d{2}|\d{4})|(?:0?[1-9]|1[0-2])[/-](?:0?[1-9]|[12]\d|3[01])[/-](?:\d{2}|\d{4})|\d{4}[/-](?:0?[1-9]|1[0-2])[/-](?:0?[1-9]|[12]\d|3[01]))\b"#
    )
    private static let idRegex = try! NSRegularExpression(
        pattern: #"(?:\b(?:id|dni|passport|pasaporte|passeport|documento|folio|rfc)\b[ \t]*[:#]?|^(?:número|numéro)[ \t]*:)[ \t]*([A-Z0-9][A-Z0-9-]{3,22}[A-Z0-9])\b(?![-/])"#,
        options: [.caseInsensitive]
    )
    private static let nameRegex = try! NSRegularExpression(
        pattern: #"^(?:nombre(?: completo)?|(?:full )?name|nom(?: complet)?)[ \t]*:[ \t]*([\p{L}\p{M}'’.-]+(?:[ \t]+[\p{L}\p{M}'’.-]+){1,6})$"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )

    static func extractJSON(from image: UIImage, recognitionLanguages: [String]) async throws -> String {
        try Task.checkCancellation()
        let text = try await recognizedText(from: image, recognitionLanguages: recognitionLanguages)
        try Task.checkCancellation()

        let task = Task.detached(priority: .userInitiated) { () throws -> String in
            try documentJSON(from: text)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func documentJSON(from text: String) throws -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw LocalExtractionError.noText }
        let payload: [String: Any] = [
            "document_type": inferDocumentType(from: cleaned),
            "language": jsonValue(inferLanguage(from: cleaned)),
            "raw_text": text,
            "fields": inferFields(from: cleaned)
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    // Spaces at the edges can be part of an empty first or last table cell.
    static func transcriptionLine(_ line: String) -> String? {
        line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : line
    }

    static func recognizedText(from image: UIImage, recognitionLanguages: [String]) async throws -> String {
        try Task.checkCancellation()

        let cgImage: CGImage
        let orientation: CGImagePropertyOrientation
        if let directCG = image.cgImage {
            cgImage = directCG
            orientation = image.cgImagePropertyOrientation
        } else if let normalized = DocumentImagePipeline.uprightCGImage(from: image) {
            cgImage = normalized
            orientation = .up
        } else {
            throw LocalExtractionError.invalidImage
        }

        guard cgImage.width >= DocumentImagePipeline.minVisionPixelDimension,
              cgImage.height >= DocumentImagePipeline.minVisionPixelDimension else {
            throw LocalExtractionError.invalidImage
        }

        let boxHolder = LockBox<OnceVisionContinuationBox<String>>()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let box = OnceVisionContinuationBox<String>(continuation)
                boxHolder.set(box)

                if Task.isCancelled {
                    box.cancel()
                    return
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    autoreleasepool {
                        guard !box.isCancelled else { return }

                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        request.usesLanguageCorrection = true
                        request.minimumTextHeight = 0.012
                        request.recognitionLanguages = recognitionLanguages

                        let activeRequest = LockBox<VNRequest>()
                        activeRequest.set(request)
                        box.setCancelAction { activeRequest.get()?.cancel() }

                        guard !box.isCancelled else { return }

                        let handler = VNImageRequestHandler(
                            cgImage: cgImage,
                            orientation: orientation,
                            options: [:]
                        )
                        do {
                            try handler.perform([request])
                            guard !box.isCancelled else { return }
                            let parts = (request.results ?? []).compactMap { observation -> LocalReceiptRows.Fragment? in
                                guard let top = observation.topCandidates(1).first,
                                      let text = transcriptionLine(top.string) else { return nil }
                                return LocalReceiptRows.Fragment(text: text, bounds: observation.boundingBox)
                            }
                            let text = LocalReceiptRows.transcript(parts) { region in
                                ReceiptColumnReader.read(region, in: cgImage, orientation: orientation) { extra in
                                    activeRequest.set(extra)
                                    return !box.isCancelled
                                }
                            }
                            if !box.isCancelled { box.resume(with: .success(text)) }
                        } catch {
                            if box.isCancelled {
                                box.resume(with: .failure(CancellationError()))
                            } else {
                                box.resume(with: .failure(error))
                            }
                        }
                    }
                }
            }
        } onCancel: {
            boxHolder.get()?.cancel()
        }
    }

    /// Exposes the exact single-resume continuation bridge so regression tests can verify dual error callback + perform throw safety.
    static func runDualCallbackBridgeForTesting(
        _ driver: @escaping @Sendable (_ callback: @Sendable (Result<String, Error>) -> Void) throws -> Void
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let box = OnceVisionContinuationBox<String>(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try driver { result in
                        box.resume(with: result)
                    }
                } catch {
                    box.resume(with: .failure(error))
                }
            }
        }
    }

    private static func inferDocumentType(from text: String) -> String {
        let lower = text.lowercased()
        if lower.hasPrefix("contrato") || lower.hasPrefix("residential lease agreement") || lower.hasPrefix("contrat ") {
            return "contract"
        }
        if lower.contains("factura") || lower.contains("invoice") {
            return "invoice"
        }
        if lower.contains("ticket") || lower.contains("receipt") {
            return "receipt"
        }
        let words = Set(lower.split(whereSeparator: { !$0.isLetter }).map(String.init))
        if words.contains("dni") || lower.contains("passport") || lower.contains("id card") || lower.contains("identidad") {
            return "identity_document"
        }
        return "unknown"
    }

    private static func inferLanguage(from text: String) -> String? {
        let words = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        // "la" and "de" occur in both Spanish and French.
        let signals = [
            "es": ["el", "para", "factura", "domicilio", "identidad", "contrato", "precio", "nombre", "gracias"],
            "fr": ["le", "bonjour", "adresse", "numéro", "identité", "facture", "vous", "merci", "prix"],
            "en": ["the", "this", "invoice", "address", "receipt", "price", "thank", "name", "agreement"]
        ]
        let scores = signals.mapValues { words.intersection($0).count }
        let best = scores.values.max() ?? 0
        let matches = scores.filter { $0.value == best }
        return best > 0 && matches.count == 1 ? matches.first?.key : nil
    }

    private static func inferFields(from text: String) -> [String: Any] {
        let lines = text.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }

        let fullName = firstMatch(in: text, regex: nameRegex, group: 1)
        let email = firstMatch(in: text, regex: emailRegex)
        // Skip account lines even if part of the identifier resembles a date or a phone.
        let documentLines = lines.filter { line in
            let words = line.lowercased().split(whereSeparator: { !$0.isLetter })
            return !words.contains(where: { ["cuenta", "account", "compte", "clabe", "iban"].contains(String($0)) })
        }
        let phone = documentLines.lazy.compactMap { line -> String? in
            guard let value = firstMatch(in: line, regex: phoneRegex, group: 1),
                  (8...15).contains(value.filter(\.isNumber).count),
                  firstMatch(in: value, regex: dateRegex) == nil else { return nil }
            return value
        }.first
        let date = documentLines.lazy.compactMap { line -> String? in
            let lower = line.lowercased()
            guard !lower.contains("nacimiento"), !lower.contains("birth"), !lower.contains("naissance") else { return nil }
            return firstMatch(in: line, regex: dateRegex)
        }.first
        let id = documentLines.lazy.compactMap { line -> String? in
            guard let value = firstMatch(in: line, regex: idRegex, group: 1),
                  value.contains(where: \.isNumber) else { return nil }
            return value
        }.first
        let address = lines.first(where: isLikelyAddress)

        return [
            "full_name": jsonValue(fullName),
            "id_number": jsonValue(id),
            "date": jsonValue(date),
            "address": jsonValue(address),
            "email": jsonValue(email),
            "phone": jsonValue(phone)
        ]
    }

    private static func isLikelyAddress(_ line: String) -> Bool {
        let words = line.lowercased().split(whereSeparator: { !$0.isLetter })
        let markers = ["calle", "av", "avenida", "street", "st", "road", "rd", "blvd", "boulevard", "rue", "piso", "cp", "zip"]
        return line.contains(where: \.isNumber) && words.contains { markers.contains(String($0)) }
    }

    private static func firstMatch(in text: String, regex: NSRegularExpression, group: Int = 0) -> String? {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let swiftRange = Range(match.range(at: group), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private static func jsonValue(_ value: String?) -> Any {
        guard let value else { return NSNull() }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? NSNull() : trimmed
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

enum ScanExtractionOutcome: Equatable {
    case cloudSuccess(json: String)
    case localSuccess(json: String, showFallbackNotice: Bool)
    case failure(message: String)
    case cancelledOrSuperseded
}

/// Manages scan cancellation, generation tokens (preventing stale results from overwriting state),
/// iOS background task assertions during in-flight scans, and memory-warning cache eviction.
@MainActor
final class ScanSessionController {
    private static let logger = Logger(subsystem: "com.mitre88.scanmeia", category: "extraction")

    private(set) var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?
    private var activeTaskGeneration: UInt64?
    private var onExpiration: (@MainActor () -> Void)?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init() {
        Task {
            await ExportArtifactStore.shared.performLaunchCleanup()
        }
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: .main
            ) { _ in
                URLCache.shared.removeAllCachedResponses()
                Task {
                    await ExportArtifactStore.shared.evictInMemoryCache()
                }
            }
        )
        observers.append(
            nc.addObserver(
                forName: UIApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task {
                    await ExportArtifactStore.shared.purgeAllTemporaryFiles()
                }
            }
        )
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func beginScan(onExpiration: (@MainActor () -> Void)? = nil) -> UInt64 {
        activeTask?.cancel()
        activeTask = nil
        endBackgroundAssertion()

        generation &+= 1
        let current = generation
        activeTaskGeneration = current
        self.onExpiration = onExpiration
        beginBackgroundAssertion(for: current)
        return current
    }

    func registerTask(_ task: Task<Void, Never>, for targetGeneration: UInt64) {
        guard activeTaskGeneration == targetGeneration else {
            task.cancel()
            return
        }
        activeTask = task
    }

    func isCurrent(_ targetGeneration: UInt64) -> Bool {
        activeTaskGeneration == targetGeneration && !Task.isCancelled
    }

    @discardableResult
    func finishScan(for targetGeneration: UInt64) -> Bool {
        guard activeTaskGeneration == targetGeneration else { return false }
        activeTaskGeneration = nil
        onExpiration = nil
        activeTask = nil
        endBackgroundAssertion()
        return true
    }

    func cancelActiveScan() {
        generation &+= 1
        activeTaskGeneration = nil
        onExpiration = nil
        activeTask?.cancel()
        activeTask = nil
        endBackgroundAssertion()
    }

    func expireScan(for targetGeneration: UInt64) {
        // A queued expiration can arrive after a retry or a successful scan.
        guard activeTaskGeneration == targetGeneration else { return }
        let notify = onExpiration
        cancelActiveScan()
        notify?()
    }

    func executeExtraction(
        image: UIImage,
        allowCloud: Bool,
        generation targetGeneration: UInt64,
        locale: String = L10n.resolvedLanguageCode,
        recognitionLanguages: [String] = L10n.recognitionLanguages,
        cloudClient: CloudClient = CloudClient(),
        localExtractor: @Sendable (UIImage, [String]) async throws -> String = LocalDocumentExtractor.extractJSON(from:recognitionLanguages:)
    ) async -> ScanExtractionOutcome {
        guard isCurrent(targetGeneration) else {
            return .cancelledOrSuperseded
        }

        if !allowCloud {
            do {
                let localJSON = try await localExtractor(image, recognitionLanguages)
                guard isCurrent(targetGeneration) else { return .cancelledOrSuperseded }
                return .localSuccess(json: localJSON, showFallbackNotice: false)
            } catch is CancellationError {
                return .cancelledOrSuperseded
            } catch {
                guard isCurrent(targetGeneration) else { return .cancelledOrSuperseded }
                return .failure(message: L10n.t("error.empty"))
            }
        }

        do {
            let cloudJSON = try await cloudClient.extract(from: image, locale: locale)
            guard isCurrent(targetGeneration) else { return .cancelledOrSuperseded }
            return .cloudSuccess(json: cloudJSON)
        } catch let cloudError {
            if Self.isCancellation(cloudError) || !isCurrent(targetGeneration) {
                return .cancelledOrSuperseded
            }

            Self.logger.error("Cloud extraction failed: \(Self.safeErrorSummary(cloudError), privacy: .public)")

            do {
                let fallbackJSON = try await localExtractor(image, recognitionLanguages)
                guard isCurrent(targetGeneration) else { return .cancelledOrSuperseded }
                return .localSuccess(json: fallbackJSON, showFallbackNotice: true)
            } catch let fallbackError {
                if Self.isCancellation(fallbackError) || !isCurrent(targetGeneration) {
                    return .cancelledOrSuperseded
                }
                return .failure(message: Self.userFacingErrorMessage(for: cloudError))
            }
        }
    }

    static func userFacingErrorMessage(for cloudError: Error) -> String {
        switch cloudError {
        case let urlError as URLError:
            return L10n.t(urlError.code == .timedOut ? "error.timeout" : "error.network")
        case CloudClient.ClientError.timeout, CloudClient.ClientError.receiptTimeout:
            return L10n.t("error.timeout")
        case CloudClient.ClientError.invalidImage:
            return L10n.t("error.api.invalid_image")
        default:
            return L10n.t("error.generic")
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return Task.isCancelled
    }

    private static func safeErrorSummary(_ error: Error) -> String {
        switch error {
        case let clientError as CloudClient.ClientError:
            return String(describing: clientError)
        case let urlError as URLError:
            return "URLError(\(urlError.code.rawValue))"
        default:
            return String(describing: type(of: error))
        }
    }

    private func beginBackgroundAssertion(for targetGeneration: UInt64) {
        let app = UIApplication.shared
        backgroundTaskID = app.beginBackgroundTask(withName: "com.mitre88.scanmeia.extract") { [weak self] in
            MainActor.assumeIsolated {
                self?.expireScan(for: targetGeneration)
            }
        }
    }

    private func endBackgroundAssertion() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}
