import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import ScanMeIA

// MARK: - URLProtocol Stub for CloudClient Failure & Edge Cases

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct StubResponse: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let error: URLError?
        let delayNanoseconds: UInt64
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (URLRequest) -> StubResponse] = [:]

    static func register(id: String, handler: @escaping @Sendable (URLRequest) -> StubResponse) {
        lock.lock()
        handlers[id] = handler
        lock.unlock()
    }

    static func unregister(id: String) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "stub.scanmeia.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let id = request.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        Self.lock.lock()
        let handler = Self.handlers[id]
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let response = handler(request)
        let send = { [weak self] in
            guard let self else { return }
            if let error = response.error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let http = HTTPURLResponse(
                url: self.request.url ?? URL(string: "https://stub.scanmeia.test")!,
                statusCode: response.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: response.headers
            )!
            self.client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: response.body)
            self.client?.urlProtocolDidFinishLoading(self)
        }

        if response.delayNanoseconds > 0 {
            DispatchQueue.global().asyncAfter(
                deadline: .now() + .nanoseconds(Int(response.delayNanoseconds)),
                execute: send
            )
        } else {
            send()
        }
    }

    override func stopLoading() {}
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private func makeStubSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
}

private func makeSyntheticImage(width: Int, height: Int, topLeftMarker: Bool = false) -> UIImage {
    let size = CGSize(width: width, height: height)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        if topLeftMarker {
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: max(1, width / 3), height: max(1, height / 3)))
        }
    }
}

private func makeEXIFRotatedJPEGData(width: Int, height: Int, exifOrientation: Int) throws -> Data {
    // Draw an image with a dark block in top-left of raw pixels; with EXIF .right (6, 90 CW),
    // top-left of raw pixels moves to top-right when displayed upright.
    let raw = makeSyntheticImage(width: width, height: height, topLeftMarker: true)
    let cg = try #require(raw.cgImage)
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(
        data as CFMutableData,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ))
    let props: [CFString: Any] = [
        kCGImagePropertyOrientation: exifOrientation,
        kCGImageDestinationLossyCompressionQuality: 0.95
    ]
    CGImageDestinationAddImage(dest, cg, props as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    return data as Data
}

private func pixelBrightness(in cgImage: CGImage, x: Int, y: Int) -> UInt8 {
    var pixel = [UInt8](repeating: 0, count: 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &pixel,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return 128 }
    ctx.draw(
        cgImage,
        in: CGRect(x: -x, y: -(cgImage.height - 1 - y), width: cgImage.width, height: cgImage.height)
    )
    return UInt8((Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 3)
}

private func countScanMeIATempArtifacts() -> Int {
    let tmp = FileManager.default.temporaryDirectory
    guard let items = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else {
        return 0
    }
    var count = 0
    for item in items where item.lastPathComponent.lowercased().hasPrefix("scanmeia") {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue {
            if let enumerator = FileManager.default.enumerator(at: item, includingPropertiesForKeys: nil) {
                for case let child as URL in enumerator {
                    var childDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: child.path, isDirectory: &childDir), !childDir.boolValue {
                        count += 1
                    }
                }
            }
        } else {
            count += 1
        }
    }
    return count
}

@Suite(.serialized)
struct PerformanceAndStabilityTests {
    // MARK: - Suspect 1 & 2: Deferred Off-Main-Thread Export, Shared CIContext, Cleanup

    @Test @MainActor
    func exportPanelRedrawsCreateZeroTempFilesAndZeroCIRenders() async throws {
        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
        DocumentImagePipeline.resetCIRenderCount()

        let image = makeSyntheticImage(width: 800, height: 1000, topLeftMarker: true)
        let json = #"{"document_type":"invoice","language":"es","raw_text":"Factura 123"}"#

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let host = UIHostingController(rootView: AnyView(ExportPanel(json: json, image: image).id(0)))
        window.rootViewController = host
        window.makeKeyAndVisible()

        for i in 1 ... 6 {
            host.rootView = AnyView(ExportPanel(json: json, image: image).id(i))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }

        #expect(countScanMeIATempArtifacts() == 0)
        #expect(DocumentImagePipeline.ciRenderCount == 0)
        window.rootViewController = nil
    }

    @Test
    func exportArtifactStoreGeneratesOnceOffMainThreadAndCleansUp() async throws {
        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
        DocumentImagePipeline.resetCIRenderCount()

        let image = makeSyntheticImage(width: 600, height: 800, topLeftMarker: true)
        let json = #"{"document_type":"receipt","language":"es","raw_text":"Total $50.00"}"#
        let snapshot = ExportSnapshot(image: image, json: json)

        let pdfURL1 = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: snapshot)
        let pdfURL2 = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: snapshot)
        let pngURL = try await ExportArtifactStore.shared.exportFileURL(for: .png, snapshot: snapshot)
        let jsonURL = try await ExportArtifactStore.shared.exportFileURL(for: .json, snapshot: snapshot)
        let txtURL = try await ExportArtifactStore.shared.exportFileURL(for: .txt, snapshot: snapshot)

        // Cached once per result, and Core Image ran only ONCE across PDF + PNG.
        #expect(pdfURL1 == pdfURL2)
        #expect(DocumentImagePipeline.ciRenderCount == 1)

        let pdfData = try Data(contentsOf: pdfURL1)
        let pngData = try Data(contentsOf: pngURL)
        #expect(pdfData.starts(with: Data("%PDF-".utf8)))
        #expect(pngData.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))
        #expect(try String(contentsOf: jsonURL, encoding: .utf8).contains("Total $50.00"))
        #expect(try String(contentsOf: txtURL, encoding: .utf8).contains("Total $50.00"))

        // Memory warning evicts in-memory CGImage cache.
        #expect(await ExportArtifactStore.shared.hasCachedFilteredImageForTesting() == true)
        await ExportArtifactStore.shared.evictInMemoryCache()
        #expect(await ExportArtifactStore.shared.hasCachedFilteredImageForTesting() == false)

        // Unmounting ExportPanel (e.g. closing an export sheet while receiving app reads the file) must NOT purge active files.
        await MainActor.run {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            let host = UIHostingController(rootView: ExportPanel(json: json, image: image))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            window.rootViewController = nil
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(FileManager.default.fileExists(atPath: pdfURL1.path))

        // Resetting to empty snapshot deletes all temporary files immediately.
        let emptySnapshot = ExportSnapshot(image: nil, json: "")
        await ExportArtifactStore.shared.invalidateIfDifferent(from: emptySnapshot.token)
        #expect(countScanMeIATempArtifacts() == 0)
        #expect(!FileManager.default.fileExists(atPath: pdfURL1.path))
    }

    @Test
    func exportResultTokenUsesNeverReusedMonotonicIdentityAcrossEqualSizedImages() async throws {
        await ExportArtifactStore.shared.purgeAllTemporaryFiles()

        var firstRevision: UInt64 = 0
        var firstPNGData = Data()
        try await {
            let imageA = makeSyntheticImage(width: 400, height: 400, topLeftMarker: true)
            let snapA = ExportSnapshot(image: imageA, json: "")
            firstRevision = snapA.token.imageRevision
            let urlA = try await ExportArtifactStore.shared.exportFileURL(for: .png, snapshot: snapA)
            firstPNGData = try Data(contentsOf: urlA)
        }()

        // Distinct image of identical dimensions and identical empty JSON must get a higher revision and never return imageA's file.
        let imageB = makeSyntheticImage(width: 400, height: 400, topLeftMarker: false)
        let snapB = ExportSnapshot(image: imageB, json: "")
        #expect(snapB.token.imageRevision > firstRevision)
        #expect(snapB.token != ExportResultToken(
            imageRevision: firstRevision,
            pixelWidth: 400,
            pixelHeight: 400,
            orientationRaw: imageB.imageOrientation.rawValue,
            trimmedJSON: ""
        ))

        let urlB = try await ExportArtifactStore.shared.exportFileURL(for: .png, snapshot: snapB)
        let secondPNGData = try Data(contentsOf: urlB)
        #expect(secondPNGData != firstPNGData)

        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
    }

    // MARK: - Suspect 3 & 7: ImageIO Downsampling, EXIF Orientation, Huge & Tiny Images

    @Test
    func downsamplesOversizedPhotosAndNormalizesEXIFOrientation() throws {
        #expect(DocumentImagePipeline.maxIntakePixelDimension == 3_200)
        let photo12MP = makeSyntheticImage(width: 4_032, height: 3_024)
        let downsampled12MP = try #require(DocumentImagePipeline.normalizeForIntake(photo12MP))
        #expect(downsampled12MP.cgImage?.width == 3_200)
        #expect(downsampled12MP.cgImage?.height == 2_400)

        // 400 x 200 raw image tagged EXIF .right (6 -> 90 CW) should become 200 x 400 upright (.up),
        // with raw top-left black marker rotated to top-right.
        let rotatedJPEG = try makeEXIFRotatedJPEGData(width: 400, height: 200, exifOrientation: 6)
        let normalized = try #require(DocumentImagePipeline.loadDownsampledImage(from: rotatedJPEG, maxPixelDimension: 300))

        #expect(normalized.imageOrientation == .up)
        let cg = try #require(normalized.cgImage)
        #expect(cg.width == 150)
        #expect(cg.height == 300)
        // Top-right should now be dark (< 60), bottom-left white (> 200)
        #expect(pixelBrightness(in: cg, x: cg.width - 10, y: 10) < 60)
        #expect(pixelBrightness(in: cg, x: 10, y: cg.height - 10) > 200)

        // Also verify scannedDocumentImage preserves upright EXIF orientation when given unnormalized UIImage
        let rawOriented = try #require(UIImage(data: rotatedJPEG))
        let scanned = try #require(rawOriented.scannedDocumentImage())
        #expect(scanned.imageOrientation == .up)
        let scannedCG = try #require(scanned.cgImage)
        #expect(scannedCG.width == 200)
        #expect(scannedCG.height == 400)
    }

    @Test
    func handlesTinyExtremeAspectAndEmptyImagesSafely() throws {
        let empty = UIImage()
        #expect(DocumentImagePipeline.normalizeForIntake(empty) == nil)
        #expect(DocumentImagePipeline.prepareUploadJPEGData(from: empty) == nil)

        let tiny = makeSyntheticImage(width: 1, height: 1)
        let tinyNorm = try #require(DocumentImagePipeline.normalizeForIntake(tiny))
        #expect(tinyNorm.cgImage?.width == 1)
        #expect(DocumentImagePipeline.prepareUploadJPEGData(from: tiny) != nil)

        let banner = makeSyntheticImage(width: 1, height: 5_000)
        let uploadData = try #require(DocumentImagePipeline.prepareUploadJPEGData(from: banner))
        let uploadedImg = try #require(UIImage(data: uploadData))
        #expect((uploadedImg.cgImage?.width ?? 0) >= 1)
        #expect(uploadedImg.cgImage?.height == 1_600)
    }

    // MARK: - Suspect 4, 6 & 7: CloudClient Network, HTTP Statuses, Malformed Responses, AppTransaction Timeout

    @Test
    func cloudClientHandlesStatusCodesMalformedPayloadsAndReceiptTimeout() async throws {
        let session = makeStubSession()
        let img = makeSyntheticImage(width: 320, height: 240)

        func client(id: String, timeout: Double = 2.0, token: (@Sendable () async throws -> String)? = { "test-token" }) -> CloudClient {
            CloudClient(
                session: session,
                endpoint: URL(string: "https://stub.scanmeia.test/\(id)")!,
                appTransactionTimeoutSeconds: timeout,
                tokenProvider: token
            )
        }

        // HTTP 401, 429, 502, 503, 400
        let statusCases: [(Int, CloudClient.ClientError)] = [
            (400, .invalidImage),
            (401, .unauthorized),
            (429, .rateLimited),
            (502, .server(statusCode: 502)),
            (503, .unavailable),
            (504, .timeout)
        ]
        for (code, expected) in statusCases {
            let id = "status-\(code)"
            let hits = AtomicCounter()
            StubURLProtocol.register(id: id) { _ in
                hits.increment()
                return .init(statusCode: code, headers: [:], body: Data(#"{"error":{"code":"err"}}"#.utf8), error: nil, delayNanoseconds: 0)
            }
            defer { StubURLProtocol.unregister(id: id) }

            await #expect(throws: expected) {
                _ = try await client(id: id).extract(from: img, locale: "es")
            }
            #expect(hits.value == 1) // Never retries 429/401/5xx in a storm
        }

        // Malformed responses (HTML gateway page, empty document {}, oversized >2MB body)
        let malformedBodies: [Data] = [
            Data("<html>502 Bad Gateway</html>".utf8),
            Data(#"{"document":{}}"#.utf8),
            Data(#"{"document":{"document_type":123,"raw_text":null}}"#.utf8),
            Data(repeating: 0x41, count: 2_100_000)
        ]
        for (idx, body) in malformedBodies.enumerated() {
            let id = "malformed-\(idx)"
            StubURLProtocol.register(id: id) { _ in
                .init(statusCode: 200, headers: ["Content-Type": "application/json"], body: body, error: nil, delayNanoseconds: 0)
            }
            defer { StubURLProtocol.unregister(id: id) }

            await #expect(throws: CloudClient.ClientError.invalidResponse) {
                _ = try await client(id: id).extract(from: img, locale: "es")
            }
        }

        // No network
        StubURLProtocol.register(id: "offline") { _ in
            .init(statusCode: 0, headers: [:], body: Data(), error: URLError(.notConnectedToInternet), delayNanoseconds: 0)
        }
        defer { StubURLProtocol.unregister(id: "offline") }
        do {
            _ = try await client(id: "offline").extract(from: img, locale: "es")
            Issue.record("Expected URLError.notConnectedToInternet")
        } catch let err as URLError {
            #expect(err.code == .notConnectedToInternet)
        }

        // Non-cancellable stuck token provider (ignores Swift task cancellation for 3.0 s) must time out at ~0.15 s
        let t0 = ContinuousClock.now
        await #expect(throws: CloudClient.ClientError.receiptTimeout) {
            _ = try await client(id: "receipt-hang", timeout: 0.15, token: {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
                        cont.resume(returning: "late-token")
                    }
                }
            }).extract(from: img, locale: "es")
        }
        let elapsed = ContinuousClock.now - t0
        #expect(elapsed < .milliseconds(800))

        // Parent cancellation must also resume immediately even when token provider ignores cancellation
        let tCancel0 = ContinuousClock.now
        let parentTask = Task {
            try await client(id: "receipt-cancel", timeout: 5.0, token: {
                await withCheckedContinuation { cont in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
                        cont.resume(returning: "late-token")
                    }
                }
            }).extract(from: img, locale: "es")
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        parentTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await parentTask.value
        }
        #expect((ContinuousClock.now - tCancel0) < .milliseconds(800))
    }

    // MARK: - Suspect 5: Vision Double-Resume Crash Prevention & Cancellation

    @Test
    func visionBridgeNeverDoubleResumesWhenCallbackAndPerformBothFail() async throws {
        struct SyntheticVisionError: Error, Equatable {}

        await #expect(throws: SyntheticVisionError.self) {
            _ = try await LocalDocumentExtractor.runDualCallbackBridgeForTesting { callback in
                // Exact failure sequence of VNImageRequestHandler: invokes completion handler with error AND throws!
                callback(.failure(SyntheticVisionError()))
                throw SyntheticVisionError()
            }
        }

        // Tiny 1x1 and empty images throw invalidImage cleanly instead of triggering Vision failure/crash
        await #expect(throws: LocalExtractionError.invalidImage) {
            _ = try await LocalDocumentExtractor.recognizedText(from: UIImage(), recognitionLanguages: ["es-ES"])
        }
        await #expect(throws: LocalExtractionError.invalidImage) {
            _ = try await LocalDocumentExtractor.recognizedText(
                from: makeSyntheticImage(width: 1, height: 1),
                recognitionLanguages: ["es-ES"]
            )
        }
    }

    // MARK: - Suspect 6: Cancellation & Late Results Must Never Overwrite State

    @Test @MainActor
    func scanSessionCancelsCleanlyAndRejectsStaleLateResults() async throws {
        let controller = ScanSessionController()
        let session = makeStubSession()
        let img = makeSyntheticImage(width: 300, height: 300)

        StubURLProtocol.register(id: "slow-scan") { _ in
            .init(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"document":{"document_type":"note","language":"es","raw_text":"Tardío"}}"#.utf8),
                error: nil,
                delayNanoseconds: 250_000_000
            )
        }
        defer { StubURLProtocol.unregister(id: "slow-scan") }

        let slowClient = CloudClient(
            session: session,
            endpoint: URL(string: "https://stub.scanmeia.test/slow-scan")!,
            tokenProvider: { "tok" }
        )

        let localFallbackCalls = AtomicCounter()
        let gen1 = controller.beginScan()
        let outcomeTask = Task { @MainActor in
            await controller.executeExtraction(
                image: img,
                allowCloud: true,
                generation: gen1,
                cloudClient: slowClient,
                localExtractor: { _, _ in
                    localFallbackCalls.increment()
                    return #"{"raw_text":"fallback"}"#
                }
            )
        }

        // Simulate user resetting or picking a new photo while Scan #1 is still in flight
        try await Task.sleep(nanoseconds: 40_000_000)
        controller.cancelActiveScan()

        let outcome = await outcomeTask.value
        #expect(outcome == .cancelledOrSuperseded)
        #expect(localFallbackCalls.value == 0)
        #expect(controller.finishScan(for: gen1) == false)
    }
}
