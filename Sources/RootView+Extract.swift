import Foundation
import ImageIO
import SwiftUI
import UIKit
import Vision

extension RootView {
    private enum ExtractFlowError: LocalizedError {
        case timeout

        var errorDescription: String? {
            L10n.t("error.timeout")
        }
    }

    @MainActor
    func extract(allowCloud: Bool = true) async {
        guard let img = cropped ?? image else { return }
        isLoading = true
        error = nil
        extractedJSON = ""
        defer { isLoading = false }

        if !allowCloud {
            if await tryLocalFallback(from: img) { return }
            error = L10n.t("error.empty")
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }

        guard let cloudConfig = cloudConfiguration() else {
            if await tryLocalFallback(from: img) { return }
            error = L10n.t("error.generic")
            return
        }

        let client = KimiClient(
            supabaseURL: cloudConfig.url,
            anonKey: cloudConfig.anonKey,
            functionName: cloudConfig.functionName
        )

        do {
            let json = try await performExtraction(
                using: client,
                image: img,
                prompt: ExtractionPrompt.general,
                timeoutSeconds: 14
            )
            extractedJSON = prettifiedJSON(from: json)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        } catch {
            if await tryLocalFallback(from: img) { return }
            self.error = presentableErrorMessage(from: error)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private struct CloudConfiguration {
        let url: URL
        let anonKey: String
        let functionName: String
    }

    private func cloudConfiguration() -> CloudConfiguration? {
        guard let supabaseURLValue = configValue("SUPABASE_URL"),
              !supabaseURLValue.isEmpty,
              !supabaseURLValue.contains("YOUR-PROJECT-REF"),
              let url = URL(string: supabaseURLValue) else {
            return nil
        }

        guard let anonKey = configValue("SUPABASE_ANON_KEY"),
              !anonKey.isEmpty,
              anonKey != "YOUR_SUPABASE_ANON_KEY" else {
            return nil
        }

        let functionName = configValue("SUPABASE_FUNCTION_NAME") ?? "kimi-extract"
        let trimmedFunctionName = functionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return CloudConfiguration(
            url: url,
            anonKey: anonKey,
            functionName: trimmedFunctionName.isEmpty ? "kimi-extract" : trimmedFunctionName
        )
    }

    private func configValue(_ key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func performExtraction(
        using client: KimiClient,
        image: UIImage,
        prompt: String,
        timeoutSeconds: UInt64
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await client.extract(from: image, prompt: prompt)
            }

            group.addTask {
                try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                throw ExtractFlowError.timeout
            }

            defer {
                group.cancelAll()
            }

            guard let first = try await group.next() else {
                throw KimiClient.ClientError.emptyOutput
            }
            return first
        }
    }

    private func presentableErrorMessage(from error: Error?) -> String {
        guard let error else {
            return L10n.t("error.generic")
        }

        if let localized = (error as? LocalizedError)?.errorDescription,
           !localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if error is ExtractFlowError {
                return localized
            }
        }

        if case KimiClient.ClientError.emptyOutput = error {
            return L10n.t("error.empty")
        }

        if case KimiClient.ClientError.server = error {
            return L10n.t("error.generic")
        }

        if case let KimiClient.ClientError.network(urlError) = error {
            return networkMessage(for: urlError)
        }

        if let urlError = error as? URLError {
            return networkMessage(for: urlError)
        }

        if error is CancellationError {
            return L10n.t("error.timeout")
        }

        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? L10n.t("error.generic") : raw
    }

    private func networkMessage(for error: URLError) -> String {
        switch error.code {
        case .timedOut:
            return L10n.t("error.timeout")
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return L10n.t("error.network")
        default:
            return L10n.t("error.network")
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
            throw KimiClient.ClientError.emptyOutput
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
            throw KimiClient.ClientError.invalidImageData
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
