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
        pattern: #"\+?\d[\d\s().-]{7,}\d"#
    )
    private static let dateRegex = try! NSRegularExpression(
        pattern: #"\b(?:\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}[/-]\d{1,2}[/-]\d{1,2})\b"#
    )
    private static let compactIDRegex = try! NSRegularExpression(
        pattern: #"[A-Z0-9]{6,20}"#,
        options: [.caseInsensitive]
    )
    private static let wordIDRegex = try! NSRegularExpression(
        pattern: #"\b[A-Z0-9]{7,20}\b"#,
        options: [.caseInsensitive]
    )

    static func extractJSON(from image: UIImage, recognitionLanguages: [String]) async throws -> String {
        try Task.checkCancellation()
        let text = try await recognizedText(from: image, recognitionLanguages: recognitionLanguages)
        try Task.checkCancellation()

        let task = Task.detached(priority: .userInitiated) { () throws -> String in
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
            return String(decoding: data, as: UTF8.self)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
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
                                let line = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                                return line.isEmpty ? nil : line
                            }
                            box.resume(with: .success(lines.joined(separator: "\n")))
                        }

                        request.recognitionLevel = .accurate
                        request.usesLanguageCorrection = true
                        request.minimumTextHeight = 0.012
                        request.recognitionLanguages = recognitionLanguages

                        box.setCancelAction { [weak request] in
                            request?.cancel()
                        }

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

    private static func inferLanguage(from text: String) -> String {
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

    private static func inferFields(from text: String) -> [String: Any] {
        let lines = text.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }

        let fullName = lines.first(where: isLikelyPersonName)
        let email = firstMatch(in: text, regex: emailRegex)
        let phone = firstMatch(in: text, regex: phoneRegex)
        let date = firstMatch(in: text, regex: dateRegex)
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

    private static func inferID(from text: String, lines: [String]) -> String? {
        let labeled = lines.first { line in
            let lower = line.lowercased()
            return lower.contains("dni") || lower.contains("id") || lower.contains("passport") || lower.contains("documento")
        }
        if let labeled {
            let compact = labeled.replacingOccurrences(of: " ", with: "")
            if let value = firstMatch(in: compact, regex: compactIDRegex) {
                return value
            }
        }
        return firstMatch(in: text, regex: wordIDRegex)
    }

    private static func isLikelyPersonName(_ line: String) -> Bool {
        let words = line.split(separator: " ").map(String.init)
        guard words.count >= 2, words.count <= 5 else { return false }
        let letters = line.filter(\.isLetter).count
        guard letters >= max(6, line.count / 2) else { return false }
        let lower = line.lowercased()
        let blocked = ["factura", "invoice", "address", "direccion", "domicilio", "telefono", "phone", "email"]
        return !blocked.contains(where: { lower.contains($0) })
    }

    private static func isLikelyAddress(_ line: String) -> Bool {
        let lower = line.lowercased()
        let markers = ["calle", "av", "avenida", "street", "st.", "road", "rd", "blvd", "boulevard", "suite", "piso", "cp", "zip"]
        return markers.contains(where: { lower.contains($0) })
    }

    private static func firstMatch(in text: String, regex: NSRegularExpression) -> String? {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let swiftRange = Range(match.range, in: text) else {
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
    private var activeTaskGeneration: UInt64 = 0
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []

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

    static var cancelActionTitle: String {
        let localized = L10n.t("action.cancel")
        if localized != "action.cancel" {
            return localized
        }
        switch L10n.resolvedLanguageCode {
        case "es": return "Cancelar"
        case "fr": return "Annuler"
        default: return "Cancel"
        }
    }

    func beginScan() -> UInt64 {
        activeTask?.cancel()
        activeTask = nil
        endBackgroundAssertion()

        generation &+= 1
        let current = generation
        activeTaskGeneration = current
        beginBackgroundAssertion(for: current)
        return current
    }

    func registerTask(_ task: Task<Void, Never>, for targetGeneration: UInt64) {
        guard generation == targetGeneration else {
            task.cancel()
            return
        }
        activeTask = task
    }

    func isCurrent(_ targetGeneration: UInt64) -> Bool {
        generation == targetGeneration && !Task.isCancelled
    }

    @discardableResult
    func finishScan(for targetGeneration: UInt64) -> Bool {
        if activeTaskGeneration == targetGeneration {
            activeTask = nil
            endBackgroundAssertion()
        }
        return generation == targetGeneration
    }

    func cancelActiveScan() {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        endBackgroundAssertion()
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
                guard let self else { return }
                if self.generation == targetGeneration {
                    self.cancelActiveScan()
                } else {
                    self.endBackgroundAssertion()
                }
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
