import CoreGraphics
import CoreTransferable
import Foundation
import ObjectiveC
import UIKit
import UniformTypeIdentifiers

enum ExportFormat: String, Sendable, CaseIterable {
    case pdf
    case png
    case json
    case txt

    var fileName: String {
        "scan.\(rawValue)"
    }
}

struct ExportResultToken: Hashable, Sendable {
    let imageRevision: UInt64
    let pixelWidth: Int
    let pixelHeight: Int
    let orientationRaw: Int
    let trimmedJSON: String
    var notice = ""

    var hasAnyContent: Bool {
        imageRevision != 0 || !trimmedJSON.isEmpty
    }
}

/// Assigns a strictly monotonic 64-bit stamp to each UIImage instance so pointer-address reuse after deallocation
/// can never collide with a previous person's document.
enum ScanImageIdentity {
    private final class StampBox: NSObject {
        let revision: UInt64
        init(revision: UInt64) {
            self.revision = revision
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var nextRevision: UInt64 = 0
    nonisolated(unsafe) private static let associatedKey = UnsafeRawPointer(
        UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
    )

    static func revision(for image: UIImage) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        if let existing = objc_getAssociatedObject(image, associatedKey) as? StampBox {
            return existing.revision
        }
        nextRevision &+= 1
        let assigned = nextRevision == 0 ? 1 : nextRevision
        nextRevision = assigned
        objc_setAssociatedObject(
            image,
            associatedKey,
            StampBox(revision: assigned),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return assigned
    }
}

struct ExportSnapshot: Sendable {
    let image: UIImage?
    let trimmedJSON: String
    let copyText: String
    let exportText: String
    let token: ExportResultToken

    var canExportImage: Bool { token.imageRevision != 0 }
    var canExportJSON: Bool { !trimmedJSON.isEmpty }
    var canExportTXT: Bool { !exportText.isEmpty }
    var hasExportableData: Bool { canExportImage || canExportJSON || canExportTXT }

    /// Text for TXT and Copy. A local result, the only kind with a notice, marks what was not read.
    static func formatExportText(_ text: String, notice: String?, unreadMark: String) -> String {
        guard !text.isEmpty, let notice, !notice.isEmpty else { return text }
        return ReadingBlock.replacingUnreadCells(in: text, mark: unreadMark) + "\n\n" + notice
    }

    init(image: UIImage?, json: String, notice: String? = nil, unreadMark: String = L10n.t("table.cell.unread")) {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trimmedJSON = trimmed
        self.copyText = Self.memoizedCopyText(for: trimmed)
        self.exportText = Self.formatExportText(copyText, notice: notice, unreadMark: unreadMark)

        if let image, let dims = DocumentImagePipeline.uprightPixelDimensions(of: image) {
            self.image = image
            let rev = ScanImageIdentity.revision(for: image)
            self.token = ExportResultToken(
                imageRevision: rev,
                pixelWidth: dims.width,
                pixelHeight: dims.height,
                orientationRaw: image.imageOrientation.rawValue,
                trimmedJSON: trimmed,
                notice: notice ?? ""
            )
        } else {
            self.image = nil
            self.token = ExportResultToken(
                imageRevision: 0,
                pixelWidth: 0,
                pixelHeight: 0,
                orientationRaw: 0,
                trimmedJSON: trimmed,
                notice: notice ?? ""
            )
        }
    }

    private static let memoLock = NSLock()
    nonisolated(unsafe) private static var lastRawJSON: String = ""
    nonisolated(unsafe) private static var lastLanguage: String = ""
    nonisolated(unsafe) private static var lastCopyText: String = ""

    private static func memoizedCopyText(for trimmedJSON: String) -> String {
        guard !trimmedJSON.isEmpty else { return "" }
        let lang = L10n.resolvedLanguageCode
        memoLock.lock()
        if trimmedJSON == lastRawJSON && lang == lastLanguage {
            let cached = lastCopyText
            memoLock.unlock()
            return cached
        }
        memoLock.unlock()

        let computed = ResultRegexFormatter.present(from: trimmedJSON).plainText

        memoLock.lock()
        lastRawJSON = trimmedJSON
        lastLanguage = lang
        lastCopyText = computed
        memoLock.unlock()
        return computed
    }

    static func clearMemoizedText() {
        memoLock.lock()
        defer { memoLock.unlock() }
        lastRawJSON = ""
        lastLanguage = ""
        lastCopyText = ""
    }
}

enum ExportArtifactError: Error {
    case missingContent
    case encodingFailed
}

/// Generates export files lazily off the main thread, caches them once per active scan result,
/// and deletes temporary files containing personal documents on result change, reset, or termination.
actor ExportArtifactStore {
    static let shared = ExportArtifactStore()

    private static let rootFolderName = "scanmeia-exports"
    private static let legacyPrefix = "scanmeia-"

    private var didRunStartupCleanup = false
    private var currentToken: ExportResultToken?
    private var currentResultDirectory: URL?
    private var cachedURLs: [ExportFormat: URL] = [:]
    private var cachedFilteredCGImage: CGImage?

    func exportFileURL(for format: ExportFormat, snapshot: ExportSnapshot) throws -> URL {
        performStartupCleanupIfNeeded()
        try Task.checkCancellation()

        if currentToken != snapshot.token {
            removeCurrentResultArtifacts()
            currentToken = snapshot.token
        }

        if let existing = cachedURLs[format],
           FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }

        let data: Data
        switch format {
        case .png:
            let cgImage = try filteredDocumentCGImage(for: snapshot)
            guard let encoded = DocumentImagePipeline.encodePNGData(from: cgImage) else {
                throw ExportArtifactError.encodingFailed
            }
            data = encoded
        case .pdf:
            let cgImage = try filteredDocumentCGImage(for: snapshot)
            guard let encoded = DocumentImagePipeline.encodePDFData(from: cgImage) else {
                throw ExportArtifactError.encodingFailed
            }
            data = encoded
        case .json:
            guard !snapshot.trimmedJSON.isEmpty,
                  let encoded = snapshot.trimmedJSON.data(using: .utf8) else {
                throw ExportArtifactError.missingContent
            }
            data = encoded
        case .txt:
            guard !snapshot.exportText.isEmpty,
                  let encoded = snapshot.exportText.data(using: .utf8) else {
                throw ExportArtifactError.missingContent
            }
            data = encoded
        }

        let directory = try ensureResultDirectory()
        let url = directory.appendingPathComponent(format.fileName)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        cachedURLs[format] = url
        return url
    }

    func invalidateIfDifferent(from activeToken: ExportResultToken) {
        performStartupCleanupIfNeeded()
        if !activeToken.hasAnyContent {
            removeAllArtifactsSync()
            return
        }
        if let currentToken, currentToken != activeToken {
            removeCurrentResultArtifacts()
            self.currentToken = activeToken
        }
    }

    func evictInMemoryCache() {
        cachedFilteredCGImage = nil
        ExportSnapshot.clearMemoizedText()
    }

    func performLaunchCleanup() {
        performStartupCleanupIfNeeded()
    }

    func purgeAllTemporaryFiles() {
        didRunStartupCleanup = true
        removeAllArtifactsSync()
    }

    func hasCachedFilteredImageForTesting() -> Bool {
        cachedFilteredCGImage != nil
    }

    private func filteredDocumentCGImage(for snapshot: ExportSnapshot) throws -> CGImage {
        if let cachedFilteredCGImage {
            return cachedFilteredCGImage
        }
        guard let image = snapshot.image else {
            throw ExportArtifactError.missingContent
        }
        if let filtered = DocumentImagePipeline.renderScannedDocumentCGImage(from: image) {
            cachedFilteredCGImage = filtered
            return filtered
        }
        if let fallback = DocumentImagePipeline.uprightCGImage(from: image) {
            cachedFilteredCGImage = fallback
            return fallback
        }
        throw ExportArtifactError.encodingFailed
    }

    private func ensureResultDirectory() throws -> URL {
        if let currentResultDirectory,
           FileManager.default.fileExists(atPath: currentResultDirectory.path) {
            return currentResultDirectory
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(Self.rootFolderName, isDirectory: true)
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        currentResultDirectory = dir
        return dir
    }

    private func performStartupCleanupIfNeeded() {
        guard !didRunStartupCleanup else { return }
        didRunStartupCleanup = true
        sweepTemporaryDirectory()
    }

    private func removeCurrentResultArtifacts() {
        cachedURLs.removeAll()
        cachedFilteredCGImage = nil
        if let dir = currentResultDirectory {
            try? FileManager.default.removeItem(at: dir)
            currentResultDirectory = nil
        }
    }

    private func removeAllArtifactsSync() {
        ExportSnapshot.clearMemoizedText()
        removeCurrentResultArtifacts()
        currentToken = nil
        sweepTemporaryDirectory()
    }

    private func sweepTemporaryDirectory() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let root = tmp.appendingPathComponent(Self.rootFolderName, isDirectory: true)
        try? fm.removeItem(at: root)

        guard let entries = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries where entry.lastPathComponent.lowercased().hasPrefix(Self.legacyPrefix) {
            try? fm.removeItem(at: entry)
        }
    }
}

struct PDFExportTransferable: Transferable, Sendable {
    let snapshot: ExportSnapshot

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { item in
            let url = try await ExportArtifactStore.shared.exportFileURL(for: .pdf, snapshot: item.snapshot)
            return SentTransferredFile(url, allowAccessingOriginalFile: true)
        }
    }
}

struct PNGExportTransferable: Transferable, Sendable {
    let snapshot: ExportSnapshot

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            let url = try await ExportArtifactStore.shared.exportFileURL(for: .png, snapshot: item.snapshot)
            return SentTransferredFile(url, allowAccessingOriginalFile: true)
        }
    }
}

struct JSONExportTransferable: Transferable, Sendable {
    let snapshot: ExportSnapshot

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            let url = try await ExportArtifactStore.shared.exportFileURL(for: .json, snapshot: item.snapshot)
            return SentTransferredFile(url, allowAccessingOriginalFile: true)
        }
    }
}

struct TXTExportTransferable: Transferable, Sendable {
    let snapshot: ExportSnapshot

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { item in
            let url = try await ExportArtifactStore.shared.exportFileURL(for: .txt, snapshot: item.snapshot)
            return SentTransferredFile(url, allowAccessingOriginalFile: true)
        }
    }
}
