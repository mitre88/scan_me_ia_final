import CoreImage
import Darwin
import Foundation
import ImageIO
import SwiftUI
import Testing
import UIKit
@testable import ScanMeIA

private let afterBundleLoadTimeval: timeval = {
    var tv = timeval()
    gettimeofday(&tv, nil)
    return tv
}()

private func afterProcessLaunchElapsedMs(until endTV: timeval = afterBundleLoadTimeval) -> Double {
    var kinfo = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, u_int(mib.count), &kinfo, &size, nil, 0) == 0 else { return -1 }
    let start = kinfo.kp_proc.p_un.__p_starttime
    let sec = Double(endTV.tv_sec - start.tv_sec)
    let usec = Double(endTV.tv_usec - start.tv_usec) / 1_000_000.0
    return (sec + usec) * 1_000.0
}

private struct AfterMemorySnapshot: Codable {
    let physFootprintMB: Double
    let kernelPeakMB: Double
}

private func currentAfterMemorySnapshot() -> AfterMemorySnapshot {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return AfterMemorySnapshot(physFootprintMB: -1, kernelPeakMB: -1) }
    let mb = 1_048_576.0
    return AfterMemorySnapshot(
        physFootprintMB: Double(info.phys_footprint) / mb,
        kernelPeakMB: Double(info.ledger_phys_footprint_peak) / mb
    )
}

private func afterMedian(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
}

private func afterTempFiles() -> (count: Int, totalBytes: Int64) {
    let dir = FileManager.default.temporaryDirectory
    guard let items = try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
        options: [.skipsHiddenFiles]
    ) else { return (0, 0) }
    var count = 0
    var totalBytes: Int64 = 0
    for url in items where url.lastPathComponent.lowercased().hasPrefix("scanmeia") {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let child as URL in enumerator {
                    var childDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: child.path, isDirectory: &childDir), !childDir.boolValue {
                        count += 1
                        totalBytes += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    }
                }
            }
        } else {
            count += 1
            totalBytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
    return (count, totalBytes)
}

private final class AfterLoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var _lastReceivedBodyBytes: Int = 0
    private var _firstByteArrivalUptimeNs: UInt64 = 0

    var lastReceivedBodyBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return _lastReceivedBodyBytes
    }

    var firstByteArrivalUptimeNs: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _firstByteArrivalUptimeNs
    }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    }

    func stop() { close(listenFD) }

    private func acceptLoop() {
        let body = #"{"document":{"document_type":"contract","language":"es","full_name":"Benchmark","id_number":null,"date":null,"address":null,"email":null,"phone":null,"notes":null,"raw_text":"Texto de prueba"}}"#
        let hdr = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let resp = Array(hdr.utf8)
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 { break }
            var buf = [UInt8](repeating: 0, count: 65_536)
            var data = Data()
            var seenFirst = false
            var expectedTotal: Int?
            while true {
                let n = read(client, &buf, buf.count)
                if n <= 0 { break }
                if !seenFirst {
                    let ts = DispatchTime.now().uptimeNanoseconds
                    lock.lock()
                    _firstByteArrivalUptimeNs = ts
                    lock.unlock()
                    seenFirst = true
                }
                data.append(buf, count: n)
                if expectedTotal == nil, let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) {
                    let headerStr = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
                    var contentLen = 0
                    for line in headerStr.split(separator: "\r\n") where line.lowercased().hasPrefix("content-length:") {
                        contentLen = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                    expectedTotal = headerEnd.upperBound + contentLen
                }
                if let expectedTotal, data.count >= expectedTotal { break }
            }
            lock.lock()
            _lastReceivedBodyBytes = data.count
            lock.unlock()
            _ = resp.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            close(client)
        }
    }
}

private func normalizeChars(_ s: String) -> [Character] {
    Array(s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " "))
}

private func charSimilarity(recognized: String, truth: String) -> Double {
    let a = normalizeChars(recognized)
    let b = normalizeChars(truth)
    guard !b.isEmpty else { return a.isEmpty ? 1.0 : 0.0 }
    var prev = Array(0 ... b.count)
    var curr = Array(repeating: 0, count: b.count + 1)
    for i in 1 ... max(1, a.count) {
        if a.isEmpty { break }
        curr[0] = i
        for j in 1 ... b.count {
            let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
        }
        swap(&prev, &curr)
    }
    let dist = a.isEmpty ? b.count : prev[b.count]
    return max(0.0, 1.0 - Double(dist) / Double(max(a.count, b.count)))
}

private struct AfterExportRedrawHost: View {
    let tick: Int
    let json: String
    let image: UIImage?
    var body: some View {
        VStack {
            ExportPanel(json: json, image: image)
                .id(tick)
        }
    }
}

@Suite(.serialized)
struct AfterBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SCANMEIA_RUN_BENCHMARK"] == "1")) @MainActor
    func captureAfterMetricsAndVerifyOCR() async throws {
        let environment = ProcessInfo.processInfo.environment
        var firstTestTV = timeval()
        gettimeofday(&firstTestTV, nil)
        let launchToBundleLoadMs = afterProcessLaunchElapsedMs(until: afterBundleLoadTimeval)
        let launchToFirstTestMs = afterProcessLaunchElapsedMs(until: firstTestTV)

        let samplesDir = URL(fileURLWithPath: try #require(environment["SCANMEIA_SAMPLES_DIR"]))
        let fixturesDir = URL(fileURLWithPath: try #require(environment["SCANMEIA_FIXTURES_DIR"]))
        let outputURL = samplesDir.appendingPathComponent("gemini/after-metrics.json")

        let contratoURL = samplesDir.appendingPathComponent("contrato.jpg")
        let doc12MPURL = fixturesDir.appendingPathComponent("doc_12mp.jpg")
        let doc48MPURL = fixturesDir.appendingPathComponent("doc_48mp.jpg")
        let exifRightURL = fixturesDir.appendingPathComponent("contrato_exif_right.jpg")

        let sampleJSON = #"""
        {
          "document_type": "contract",
          "language": "es",
          "full_name": "María Peña Núñez",
          "id_number": "0123456789",
          "date": "14/11/2026",
          "address": "Calle Ficticia número 123, interior 4-B, colonia Centro, CP 91000",
          "raw_text": "CONTRATO DE ARRENDAMIENTO\nEn la ciudad de Xalapa, Veracruz..."
        }
        """#

        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 430, height: 932))
        window.makeKeyAndVisible()

        // 1. Launch / First-frame RootView mount empty & with 12 MP sample photo
        UserDefaults.standard.removeObject(forKey: "SCAN_SAMPLE_IMAGE")
        let tEmpty0 = DispatchTime.now().uptimeNanoseconds
        let emptyHC = UIHostingController(rootView: RootView())
        window.rootViewController = emptyHC
        emptyHC.view.frame = window.bounds
        emptyHC.view.setNeedsLayout()
        emptyHC.view.layoutIfNeeded()
        let rootViewEmptyMountMs = Double(DispatchTime.now().uptimeNanoseconds - tEmpty0) / 1_000_000.0
        window.rootViewController = nil

        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
        UserDefaults.standard.set(doc12MPURL.path, forKey: "SCAN_SAMPLE_IMAGE")
        let tSample0 = DispatchTime.now().uptimeNanoseconds
        var rootView12MPMountMs = 0.0
        autoreleasepool {
            let sampleHC = UIHostingController(rootView: RootView())
            window.rootViewController = sampleHC
            sampleHC.view.frame = window.bounds
            sampleHC.view.setNeedsLayout()
            sampleHC.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            sampleHC.view.layoutIfNeeded()
            rootView12MPMountMs = Double(DispatchTime.now().uptimeNanoseconds - tSample0) / 1_000_000.0
            window.rootViewController = nil
        }
        UserDefaults.standard.removeObject(forKey: "SCAN_SAMPLE_IMAGE")
        let tempFilesFrom12MPLaunch = afterTempFiles()

        // 2. Redraw & Export benchmark
        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
        DocumentImagePipeline.resetCIRenderCount()

        let contratoImg = try #require(DocumentImagePipeline.loadDownsampledImage(from: contratoURL))
        var contratoRedrawsMs: [Double] = []
        let hostHC = UIHostingController(rootView: AfterExportRedrawHost(tick: 0, json: sampleJSON, image: nil))
        window.rootViewController = hostHC
        hostHC.view.frame = window.bounds
        hostHC.view.layoutIfNeeded()

        for tick in 1 ... 5 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            autoreleasepool {
                hostHC.rootView = AfterExportRedrawHost(tick: tick, json: sampleJSON, image: contratoImg)
                hostHC.view.setNeedsLayout()
                hostHC.view.layoutIfNeeded()
            }
            contratoRedrawsMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
        }
        let tempAfterContrato5Redraws = afterTempFiles()
        let ciRendersAfter5Redraws = DocumentImagePipeline.ciRenderCount

        // Measure actual export initiation main-thread time vs background generation time + 2nd export cache hit
        let snapshot = ExportSnapshot(image: contratoImg, json: sampleJSON)
        let tDispatch0 = DispatchTime.now().uptimeNanoseconds
        let exportTask = Task.detached(priority: .userInitiated) { () throws -> [URL] in
            let pdf = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: snapshot)
            let png = try await ExportArtifactStore.shared.exportFileURL(for: .png, snapshot: snapshot)
            let jsn = try await ExportArtifactStore.shared.exportFileURL(for: .json, snapshot: snapshot)
            let txt = try await ExportArtifactStore.shared.exportFileURL(for: .txt, snapshot: snapshot)
            return [pdf, png, jsn, txt]
        }
        let exportMainThreadDispatchMs = Double(DispatchTime.now().uptimeNanoseconds - tDispatch0) / 1_000_000.0
        _ = try await exportTask.value
        let exportAll4OffMainWallMs = Double(DispatchTime.now().uptimeNanoseconds - tDispatch0) / 1_000_000.0
        let ciRendersAfterAll4Exports = DocumentImagePipeline.ciRenderCount

        let tCached0 = DispatchTime.now().uptimeNanoseconds
        _ = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: snapshot)
        let cachedSecondExportMs = Double(DispatchTime.now().uptimeNanoseconds - tCached0) / 1_000_000.0
        let tempDuringActiveExport = afterTempFiles()

        // Reset ExportPanel to empty and verify immediate temp file cleanup
        hostHC.rootView = AfterExportRedrawHost(tick: 99, json: "", image: nil)
        hostHC.view.setNeedsLayout()
        hostHC.view.layoutIfNeeded()
        await ExportArtifactStore.shared.invalidateIfDifferent(from: ExportSnapshot(image: nil, json: "").token)
        let tempAfterReset = afterTempFiles()

        // 12MP redraw cost (3 redraws after intake downsampling)
        var redraw12MPMs: [Double] = []
        if let img12 = DocumentImagePipeline.loadDownsampledImage(from: doc12MPURL) {
            for tick in 101 ... 103 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                autoreleasepool {
                    hostHC.rootView = AfterExportRedrawHost(tick: tick, json: sampleJSON, image: img12)
                    hostHC.view.setNeedsLayout()
                    hostHC.view.layoutIfNeeded()
                }
                redraw12MPMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
            }
        }
        window.rootViewController = nil

        // Shared CIContext per-call filter cost on contratoImg (5 runs)
        var ciFilterRunsMs: [Double] = []
        for _ in 0 ..< 5 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            autoreleasepool {
                _ = contratoImg.scannedDocumentImage()
            }
            ciFilterRunsMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0)
        }

        // 3. Upload preparation time via loopback server (also measuring main-thread responsiveness)
        let server = try AfterLoopbackServer()
        defer {
            server.stop()
            UserDefaults.standard.removeObject(forKey: "SCAN_API_URL")
            UserDefaults.standard.removeObject(forKey: "SCAN_DEV_TOKEN")
        }
        UserDefaults.standard.set("http://127.0.0.1:\(server.port)/api/extract", forKey: "SCAN_API_URL")
        UserDefaults.standard.set("bench-dev-token", forKey: "SCAN_DEV_TOKEN")

        func benchmarkUpload(image: UIImage, iterations: Int) async throws -> (timesMs: [Double], prepToSocketMs: [Double], payloadBytes: Int) {
            var totalMs: [Double] = []
            var prepMs: [Double] = []
            var bytes = 0
            for _ in 0 ..< iterations {
                let t0 = DispatchTime.now().uptimeNanoseconds
                _ = try await CloudClient().extract(from: image, locale: "es")
                let tEnd = DispatchTime.now().uptimeNanoseconds
                let firstByte = server.firstByteArrivalUptimeNs
                totalMs.append(Double(tEnd - t0) / 1_000_000.0)
                if firstByte >= t0 {
                    prepMs.append(Double(firstByte - t0) / 1_000_000.0)
                }
                bytes = server.lastReceivedBodyBytes
            }
            return (totalMs, prepMs, bytes)
        }

        let uploadContrato = try await benchmarkUpload(image: contratoImg, iterations: 5)
        let img12Intake = try #require(DocumentImagePipeline.loadDownsampledImage(from: doc12MPURL))
        let upload12MPIntake = try await benchmarkUpload(image: img12Intake, iterations: 5)
        let img48Intake = try #require(DocumentImagePipeline.loadDownsampledImage(from: doc48MPURL))
        let upload48MPIntake = try await benchmarkUpload(image: img48Intake, iterations: 3)

        var upload12MPRawDirectPrepMedianMs = 0.0
        if let raw12 = UIImage(contentsOfFile: doc12MPURL.path) {
            let direct12 = try await benchmarkUpload(image: raw12, iterations: 3)
            upload12MPRawDirectPrepMedianMs = afterMedian(direct12.prepToSocketMs)
        }

        // 4. Peak memory measurement for 12 MP and 48 MP photo intake + view render + upload prep + PDF/PNG export
        func measurePhotoMemoryFlow(url: URL) async throws -> [String: Double] {
            await ExportArtifactStore.shared.purgeAllTemporaryFiles()
            try await Task.sleep(for: .milliseconds(50))
            let base = currentAfterMemorySnapshot()
            var maxObserved = base.physFootprintMB
            var afterLoad = base.physFootprintMB
            var afterRender = base.physFootprintMB
            var afterUpload = base.physFootprintMB
            var afterExport = base.physFootprintMB

            try await { () async throws -> Void in
                guard let loaded = DocumentImagePipeline.loadDownsampledImage(from: url) else { return }
                afterLoad = currentAfterMemorySnapshot().physFootprintMB
                maxObserved = max(maxObserved, afterLoad)

                let hc = UIHostingController(rootView: VStack {
                    CropperView(image: loaded, selection: .constant(CropGeometry.whole))
                        .frame(height: 360)
                    ExportPanel(json: sampleJSON, image: loaded)
                })
                window.rootViewController = hc
                hc.view.frame = window.bounds
                hc.view.setNeedsLayout()
                hc.view.layoutIfNeeded()
                afterRender = currentAfterMemorySnapshot().physFootprintMB
                maxObserved = max(maxObserved, afterRender)

                _ = try await CloudClient().extract(from: loaded, locale: "es")
                afterUpload = currentAfterMemorySnapshot().physFootprintMB
                maxObserved = max(maxObserved, afterUpload)

                let snap = ExportSnapshot(image: loaded, json: sampleJSON)
                _ = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: snap)
                _ = try await ExportArtifactStore.shared.exportFileURL(for: .png, snapshot: snap)
                afterExport = currentAfterMemorySnapshot().physFootprintMB
                maxObserved = max(maxObserved, afterExport)

                window.rootViewController = nil
                await ExportArtifactStore.shared.purgeAllTemporaryFiles()
            }()

            try await Task.sleep(for: .milliseconds(50))
            let afterRelease = currentAfterMemorySnapshot()
            return [
                "baselineMB": base.physFootprintMB,
                "afterLoadMB": afterLoad,
                "afterRenderMB": afterRender,
                "afterUploadMB": afterUpload,
                "afterExportPDFAndPNGMB": afterExport,
                "peakObservedMB": maxObserved,
                "peakDeltaMB": maxObserved - base.physFootprintMB,
                "afterReleaseMB": afterRelease.physFootprintMB,
                "kernelLedgerPeakMB": afterRelease.kernelPeakMB
            ]
        }

        let mem12MP = try await measurePhotoMemoryFlow(url: doc12MPURL)
        let mem48MP = try await measurePhotoMemoryFlow(url: doc48MPURL)

        // 5. On-device Vision OCR accuracy against truth.json + EXIF right + 12MP downsampled
        let truthData = try Data(contentsOf: samplesDir.appendingPathComponent("truth.json"))
        let truthMap = try #require(JSONSerialization.jsonObject(with: truthData) as? [String: String])
        var ocrResults: [String: [String: Any]] = [:]

        for (name, truthText) in truthMap.sorted(by: { $0.key < $1.key }) {
            let imgURL = samplesDir.appendingPathComponent("\(name).jpg")
            let img = try #require(DocumentImagePipeline.loadDownsampledImage(from: imgURL))
            let langs = (name == "carta_fr") ? ["fr-FR", "en-US"] : ["es-ES", "en-US"]
            let t0 = DispatchTime.now().uptimeNanoseconds
            let recognized = try await LocalDocumentExtractor.recognizedText(from: img, recognitionLanguages: langs)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            let acc = charSimilarity(recognized: recognized, truth: truthText)
            ocrResults[name] = [
                "charAccuracy": acc,
                "durationMs": ms,
                "recognizedLength": recognized.count
            ]
        }

        if let contratoTruth = truthMap["contrato"] {
            if let exifImg = DocumentImagePipeline.loadDownsampledImage(from: exifRightURL) {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let recognized = try await LocalDocumentExtractor.recognizedText(from: exifImg, recognitionLanguages: ["es-ES", "en-US"])
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                var croppedAcc = -1.0
                if let cg = exifImg.cgImage {
                    let afterCrop = UIImage(cgImage: cg) // Simulates CropperView UIImage(cgImage:) output
                    let croppedText = (try? await LocalDocumentExtractor.recognizedText(from: afterCrop, recognitionLanguages: ["es-ES", "en-US"])) ?? ""
                    croppedAcc = charSimilarity(recognized: croppedText, truth: contratoTruth)
                }
                ocrResults["contrato_exif_right"] = [
                    "imageOrientationAfterIntakeRaw": exifImg.imageOrientation.rawValue,
                    "directVisionAccuracy": charSimilarity(recognized: recognized, truth: contratoTruth),
                    "afterCropAccuracy": croppedAcc,
                    "durationMs": ms
                ]
            }
            if let img12 = DocumentImagePipeline.loadDownsampledImage(from: doc12MPURL) {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let recognized = try await LocalDocumentExtractor.recognizedText(from: img12, recognitionLanguages: ["es-ES", "en-US"])
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                ocrResults["contrato_12mp_downsampled"] = [
                    "charAccuracy": charSimilarity(recognized: recognized, truth: contratoTruth),
                    "durationMs": ms
                ]
            }
        }

        // 6. Up to 4 real cloud scans against test server (never logging/printing/storing api-url or dev-token)
        var cloudSampleResults: [String: [String: Any]] = [:]
        let apiURLFile = samplesDir.appendingPathComponent("api-url")
        let devTokenFile = samplesDir.appendingPathComponent("dev-token")
        if environment["SCANMEIA_LIVE_BENCHMARK"] == "1",
           let rawURL = try? String(contentsOf: apiURLFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let rawToken = try? String(contentsOf: devTokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !rawURL.isEmpty,
           !rawToken.isEmpty,
           let liveEndpoint = URL(string: rawURL) {
            let liveClient = CloudClient(endpoint: liveEndpoint, tokenProvider: { rawToken })
            // 4 samples max (strictly <= 5 cap)
            for name in ["contrato", "ticket", "manuscrito", "carta_fr"] {
                guard let truthText = truthMap[name],
                      let img = DocumentImagePipeline.loadDownsampledImage(from: samplesDir.appendingPathComponent("\(name).jpg")) else {
                    continue
                }
                let locale = (name == "carta_fr") ? "fr" : "es"
                let t0 = DispatchTime.now().uptimeNanoseconds
                do {
                    let jsonStr = try await liveClient.extract(from: img, locale: locale)
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                    let obj = (try? JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any]) ?? [:]
                    let rawText = (obj["raw_text"] as? String) ?? ""
                    let docType = (obj["document_type"] as? String) ?? "unknown"
                    cloudSampleResults[name] = [
                        "ok": true,
                        "documentType": docType,
                        "charAccuracy": charSimilarity(recognized: rawText, truth: truthText),
                        "durationMs": ms
                    ]
                } catch {
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                    cloudSampleResults[name] = [
                        "ok": false,
                        "errorType": String(describing: error),
                        "durationMs": ms
                    ]
                }
            }
        }

        await ExportArtifactStore.shared.purgeAllTemporaryFiles()
        let finalTempFiles = afterTempFiles()

        let report: [String: Any] = [
            "phase": "after",
            "simulatorOnly": true,
            "device": "ScanMeIA iPhone (iPhone 17 Pro Max simulator, iOS 27.0)",
            "launchTime": [
                "kernelExecToBundleLoadMs": launchToBundleLoadMs,
                "kernelExecToFirstMainActorTestMs": launchToFirstTestMs,
                "rootViewEmptyMountMs": rootViewEmptyMountMs,
                "rootViewWith12MPSampleMountMs": rootView12MPMountMs,
                "tempFilesCreatedDuring12MPLaunch": tempFilesFrom12MPLaunch.count
            ],
            "redrawAndExport": [
                "contratoRedrawTimesMs": contratoRedrawsMs,
                "contratoRedrawMedianMs": afterMedian(contratoRedrawsMs),
                "contrato5RedrawsTotalMainThreadMs": contratoRedrawsMs.reduce(0, +),
                "photo12MPRedrawTimesMs": redraw12MPMs,
                "photo12MPRedrawMedianMs": afterMedian(redraw12MPMs),
                "ciFilterPerCallTimesMs": ciFilterRunsMs,
                "ciFilterPerCallMedianMs": afterMedian(ciFilterRunsMs),
                "ciRendersDuring5Redraws": ciRendersAfter5Redraws,
                "exportMainThreadDispatchMs": exportMainThreadDispatchMs,
                "exportAll4OffMainWallMs": exportAll4OffMainWallMs,
                "exportCachedSecondPDFMs": cachedSecondExportMs,
                "ciRendersForAll4Exports": ciRendersAfterAll4Exports,
                "tempFilesAfter5RedrawsNoExport": tempAfterContrato5Redraws.count,
                "tempBytesAfter5RedrawsNoExport": tempAfterContrato5Redraws.totalBytes,
                "tempFilesWhileExportActive": tempDuringActiveExport.count,
                "tempFilesRemainingAfterReset": tempAfterReset.count,
                "totalTempFilesRemainingAtSuiteEnd": finalTempFiles.count
            ],
            "uploadPreparation": [
                "contratoTotalMs": uploadContrato.timesMs,
                "contratoPrepMedianMs": afterMedian(uploadContrato.prepToSocketMs),
                "contratoPayloadBytes": uploadContrato.payloadBytes,
                "photo12MPIntakeTotalMs": upload12MPIntake.timesMs,
                "photo12MPIntakePrepMedianMs": afterMedian(upload12MPIntake.prepToSocketMs),
                "photo12MPPayloadBytes": upload12MPIntake.payloadBytes,
                "photo12MPRawDirectPrepMedianMs": upload12MPRawDirectPrepMedianMs,
                "photo48MPIntakeTotalMs": upload48MPIntake.timesMs,
                "photo48MPIntakePrepMedianMs": afterMedian(upload48MPIntake.prepToSocketMs),
                "photo48MPPayloadBytes": upload48MPIntake.payloadBytes
            ],
            "memory": [
                "photo12MP": mem12MP,
                "photo48MP": mem48MP
            ],
            "visionOCR": ocrResults,
            "liveCloudScans": cloudSampleResults
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try jsonData.write(to: outputURL, options: .atomic)
        #expect(FileManager.default.fileExists(atPath: outputURL.path))
    }
}
