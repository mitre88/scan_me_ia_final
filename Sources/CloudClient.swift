import Foundation
import StoreKit
import UIKit

/// Sends a document to the ScanMeIA server, which holds the AI provider keys.
struct CloudClient: Sendable {
    enum ClientError: Error, Equatable {
        case invalidImage
        case unauthorized
        case rateLimited
        case unavailable
        case timeout
        case receiptTimeout
        case server(statusCode: Int)
        case invalidResponse
    }

    private static let maxImageDimension: Int = DocumentImagePipeline.maxUploadPixelDimension
    private static let preferredImageBytes: Int = DocumentImagePipeline.preferredUploadBytes
    private static let maxResponseBytes: Int = 2_000_000

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 58
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    private static var defaultEndpoint: URL {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "SCAN_API_URL"),
           !override.isEmpty,
           let url = URL(string: override) {
            return url
        }
        #endif
        return URL(string: "https://scanmeia.vercel.app/api/extract")!
    }

    private struct Payload: Encodable, Sendable {
        let image: String
        let media_type = "image/jpeg"
        let locale: String
    }

    private let session: URLSession
    private let endpointOverride: URL?
    private let appTransactionTimeoutSeconds: Double
    private let tokenProvider: (@Sendable () async throws -> String)?

    init(
        session: URLSession = Self.defaultSession,
        endpoint: URL? = nil,
        appTransactionTimeoutSeconds: Double = 6.0,
        tokenProvider: (@Sendable () async throws -> String)? = nil
    ) {
        self.session = session
        self.endpointOverride = endpoint
        self.appTransactionTimeoutSeconds = appTransactionTimeoutSeconds
        self.tokenProvider = tokenProvider
    }

    /// Returns the extracted fields as JSON text.
    func extract(from image: UIImage, locale: String) async throws -> String {
        try Task.checkCancellation()

        let requestBody = try await Self.encodeUploadPayloadOffMainThread(from: image, locale: locale)
        try Task.checkCancellation()

        let token = try await resolveAccessToken()
        try Task.checkCancellation()

        let targetURL = endpointOverride ?? Self.defaultEndpoint
        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestBody

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }

        try Task.checkCancellation()

        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }

        switch http.statusCode {
        case 200:
            return try await Self.decodeAndFormatDocumentOffMainThread(from: data)
        case 400, 413:
            throw ClientError.invalidImage
        case 401:
            await AppTransactionTokenCache.shared.invalidate()
            throw ClientError.unauthorized
        case 408, 504:
            throw ClientError.timeout
        case 429:
            throw ClientError.rateLimited
        case 503:
            throw ClientError.unavailable
        default:
            throw ClientError.server(statusCode: http.statusCode)
        }
    }

    private func resolveAccessToken() async throws -> String {
        if let tokenProvider {
            return try await Self.runWithTimeout(seconds: appTransactionTimeoutSeconds) {
                try await tokenProvider()
            }
        }

        #if DEBUG
        if let devToken = UserDefaults.standard.string(forKey: "SCAN_DEV_TOKEN"), !devToken.isEmpty {
            return devToken
        }
        #endif

        if let cached = await AppTransactionTokenCache.shared.cachedToken() {
            return cached
        }

        let jws = try await Self.runWithTimeout(seconds: appTransactionTimeoutSeconds) {
            try await AppTransaction.shared.jwsRepresentation
        }
        await AppTransactionTokenCache.shared.store(jws)
        return jws
    }

    static func runWithTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let clampedNs = UInt64(max(0.01, seconds) * 1_000_000_000)
        let boxHolder = TimeoutContinuationHolder<T>()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let box = OnceVisionContinuationBox<T>(continuation)
                boxHolder.set(box)

                if Task.isCancelled {
                    box.cancel()
                    return
                }

                let timerHolder = TaskReferenceHolder()
                let worker = Task.detached(priority: .userInitiated) {
                    do {
                        let value = try await operation()
                        timerHolder.cancel()
                        box.resume(with: .success(value))
                    } catch {
                        timerHolder.cancel()
                        box.resume(with: .failure(error))
                    }
                }

                let timer = Task.detached(priority: .userInitiated) {
                    do {
                        try await Task.sleep(nanoseconds: clampedNs)
                        box.resume(with: .failure(ClientError.receiptTimeout))
                        worker.cancel()
                    } catch {
                        // Cancelled because worker or parent cancellation finished first.
                    }
                }
                timerHolder.set(timer)

                box.setCancelAction {
                    worker.cancel()
                    timer.cancel()
                }
            }
        } onCancel: {
            boxHolder.get()?.cancel()
        }
    }

    private static func encodeUploadPayloadOffMainThread(from image: UIImage, locale: String) async throws -> Data {
        let task = Task.detached(priority: .userInitiated) { () throws -> Data in
            try Task.checkCancellation()
            guard let jpegData = DocumentImagePipeline.prepareUploadJPEGData(
                from: image,
                maxDimension: maxImageDimension,
                preferredBytes: preferredImageBytes
            ) else {
                throw ClientError.invalidImage
            }
            try Task.checkCancellation()
            return try autoreleasepool {
                let base64 = jpegData.base64EncodedString()
                return try JSONEncoder().encode(Payload(image: base64, locale: locale))
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func decodeAndFormatDocumentOffMainThread(from data: Data) async throws -> String {
        guard !data.isEmpty, data.count <= maxResponseBytes else {
            throw ClientError.invalidResponse
        }
        let task = Task.detached(priority: .userInitiated) { () throws -> String in
            try Task.checkCancellation()
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let document = object["document"] as? [String: Any],
                  document["document_type"] is String,
                  let text = document["raw_text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  JSONSerialization.isValidJSONObject(document),
                  let pretty = try? JSONSerialization.data(
                      withJSONObject: document,
                      options: [.prettyPrinted, .sortedKeys]
                  ) else {
                throw ClientError.invalidResponse
            }
            return String(decoding: pretty, as: UTF8.self)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

private actor AppTransactionTokenCache {
    static let shared = AppTransactionTokenCache()
    private var jws: String?

    func cachedToken() -> String? {
        jws
    }

    func store(_ token: String) {
        jws = token
    }

    func invalidate() {
        jws = nil
    }
}

private final class TimeoutContinuationHolder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var box: OnceVisionContinuationBox<T>?

    func set(_ newBox: OnceVisionContinuationBox<T>) {
        lock.lock()
        box = newBox
        lock.unlock()
    }

    func get() -> OnceVisionContinuationBox<T>? {
        lock.lock()
        defer { lock.unlock() }
        return box
    }
}

private final class TaskReferenceHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false

    func set(_ newTask: Task<Void, Never>) {
        var cancelNow = false
        lock.lock()
        if cancelled {
            cancelNow = true
        } else {
            task = newTask
        }
        lock.unlock()
        if cancelNow {
            newTask.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let active = task
        task = nil
        lock.unlock()
        active?.cancel()
    }
}
