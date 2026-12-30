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
            "fields": inferFields(from: cleaned),
            "confidence": 0.58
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

                        let request = VNRecognizeTextRequest { request, error in
                            if box.isCancelled {
                                box.resume(with: .failure(CancellationError()))
                                return
                            }
                            if let error {
                                box.resume(with: .failure(error))
                                return
                            }
                            let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                            let lines = observations.compactMap { observation -> String? in
                                guard let top = observation.topCandidates(1).first else { return nil }
                                return transcriptionLine(top.string)
                            }
                            box.resume(with: .success(lines.joined(separator: "\n")))
                        }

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
                            // Safety net if perform returns without invoking completionHandler.
                            box.resume(with: .success(""))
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
        if lower.contains("dni") || lower.contains("passport") || lower.contains("id card") || lower.contains("identidad") {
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
