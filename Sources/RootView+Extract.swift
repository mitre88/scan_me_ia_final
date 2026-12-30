import Foundation
import ImageIO
import OSLog
import SwiftUI
import UIKit
import Vision

private enum LocalExtractionError: Error {
    case noText
    case invalidImage
}

extension RootView {
    private static let logger = Logger(subsystem: "com.mitre88.scanmeia", category: "extraction")

    @MainActor
    func extract(allowCloud: Bool = true) async {
        guard let img = cropped ?? image else { return }
        isLoading = true
        error = nil
        notice = nil
        extractedJSON = ""
        defer { isLoading = false }

        guard allowCloud else {
            if await tryLocalFallback(from: img) { return }
            fail(with: L10n.t("error.empty"))
            return
        }

        do {
            extractedJSON = try await CloudClient().extract(from: img, locale: L10n.resolvedLanguageCode)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            Self.logger.error("Cloud extraction failed: \(String(describing: error), privacy: .public)")
            if await tryLocalFallback(from: img) {
                notice = L10n.t("notice.local_fallback")
            } else {
                fail(with: errorMessage(for: error))
            }
        }
    }

    @MainActor
    private func fail(with message: String) {
        error = message
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    private func errorMessage(for error: Error) -> String {
        switch error {
        case let urlError as URLError:
            return L10n.t(urlError.code == .timedOut ? "error.timeout" : "error.network")
        case CloudClient.ClientError.invalidImage:
            return L10n.t("error.api.invalid_image")
        default:
            return L10n.t("error.generic")
        }
    }

    @MainActor
    private func tryLocalFallback(from image: UIImage) async -> Bool {
        guard let local = try? await localExtractionJSON(from: image), !local.isEmpty else {
            return false
        }
        extractedJSON = prettifiedJSON(from: local)
        error = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return true
    }

    private func localExtractionJSON(from image: UIImage) async throws -> String {
        let text = try await recognizedText(from: image)
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw LocalExtractionError.noText
        }

        let payload: [String: Any] = [
            "document_type": inferDocumentType(from: cleaned),
            "language": inferLanguage(from: cleaned),
            "raw_text": cleaned,
            "fields": inferFields(from: cleaned),
            "confidence": 0.58
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        return String(data: data, encoding: .utf8) ?? cleaned
    }

    private func recognizedText(from image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else {
            throw LocalExtractionError.invalidImage
        }
        let recognitionLanguages = L10n.recognitionLanguages

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest { request, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                    let lines = observations.compactMap { observation -> String? in
                        guard let top = observation.topCandidates(1).first else { return nil }
                        let line = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        return line.isEmpty ? nil : line
                    }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                }

                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.minimumTextHeight = 0.012
                request.recognitionLanguages = recognitionLanguages

                let handler = VNImageRequestHandler(
                    cgImage: cgImage,
                    orientation: image.cgOrientation,
                    options: [:]
                )
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func inferDocumentType(from text: String) -> String {
        let lower = text.lowercased()
        if lower.contains("factura") || lower.contains("invoice") {
            return "invoice"
        }
        if lower.contains("ticket") || lower.contains("receipt") {
            return "receipt"
        }
        if lower.contains("dni") || lower.contains("passport") || lower.contains("id card") || lower.contains("identidad") {
            return "identity_document"
        }
        return "unknown"
    }

    private func inferLanguage(from text: String) -> String {
        let lower = text.lowercased()
        let spanishSignals = [" el ", " la ", " de ", " para ", " factura ", " domicilio ", "identidad", "ñ"]
        if spanishSignals.contains(where: { lower.contains($0) }) {
            return "es"
        }
        let frenchSignals = [" le ", " la ", " de ", "bonjour", "adresse", "numéro", "identité"]
        if frenchSignals.contains(where: { lower.contains($0) }) {
            return "fr"
        }
        return "en"
    }

    private func inferFields(from text: String) -> [String: Any] {
        let lines = text.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }

        let fullName = lines.first(where: isLikelyPersonName)
        let email = firstMatch(in: text, pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
        let phone = firstMatch(in: text, pattern: #"\+?\d[\d\s().-]{7,}\d"#)
        let date = firstMatch(in: text, pattern: #"\b(?:\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}[/-]\d{1,2}[/-]\d{1,2})\b"#)
        let id = inferID(from: text, lines: lines)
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

    private func inferID(from text: String, lines: [String]) -> String? {
        let labeled = lines.first { line in
            let lower = line.lowercased()
            return lower.contains("dni") || lower.contains("id") || lower.contains("passport") || lower.contains("documento")
        }
        if let labeled {
            let compact = labeled.replacingOccurrences(of: " ", with: "")
            if let value = firstMatch(in: compact, pattern: #"[A-Z0-9]{6,20}"#, options: [.caseInsensitive]) {
                return value
            }
        }
        return firstMatch(in: text, pattern: #"\b[A-Z0-9]{7,20}\b"#, options: [.caseInsensitive])
    }

    private func isLikelyPersonName(_ line: String) -> Bool {
        let words = line.split(separator: " ").map(String.init)
        guard words.count >= 2, words.count <= 5 else { return false }
        let letters = line.filter(\.isLetter).count
        guard letters >= max(6, line.count / 2) else { return false }
        let lower = line.lowercased()
        let blocked = ["factura", "invoice", "address", "direccion", "domicilio", "telefono", "phone", "email"]
        return !blocked.contains(where: { lower.contains($0) })
    }

    private func isLikelyAddress(_ line: String) -> Bool {
        let lower = line.lowercased()
        let markers = ["calle", "av", "avenida", "street", "st.", "road", "rd", "blvd", "boulevard", "suite", "piso", "cp", "zip"]
        return markers.contains(where: { lower.contains($0) })
    }

    private func firstMatch(in text: String, pattern: String, options: NSRegularExpression.Options = []) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let swiftRange = Range(match.range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private func jsonValue(_ value: String?) -> Any {
        guard let value else { return NSNull() }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? NSNull() : trimmed
    }

    private func prettifiedJSON(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [
            trimmed,
            extractJSONObject(from: trimmed),
            extractJSONArray(from: trimmed)
        ].compactMap { $0 }

        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
                  let pretty = String(data: prettyData, encoding: .utf8) else {
                continue
            }
            return pretty
        }

        return trimmed
    }

    private func extractJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else {
            return nil
        }
        return String(text[start ... end])
    }

    private func extractJSONArray(from text: String) -> String? {
        guard let start = text.firstIndex(of: "["),
              let end = text.lastIndex(of: "]") else {
            return nil
        }
        return String(text[start ... end])
    }
}

private extension UIImage {
    var cgOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up:
            return .up
        case .down:
            return .down
        case .left:
            return .left
        case .right:
            return .right
        case .upMirrored:
            return .upMirrored
        case .downMirrored:
            return .downMirrored
        case .leftMirrored:
            return .leftMirrored
        case .rightMirrored:
            return .rightMirrored
        @unknown default:
            return .up
        }
    }
}
