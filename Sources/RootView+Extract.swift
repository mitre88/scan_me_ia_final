import Foundation
import SwiftUI
import UIKit

extension RootView {
    @MainActor
    func startExtraction(allowCloud: Bool = true) {
        guard let img = cropped ?? image else { return }
        let currentGeneration = scanSession.beginScan { [loading = $isLoading, message = $error] in
            loading.wrappedValue = false
            message.wrappedValue = L10n.t("error.timeout")
        }
        isLoading = true
        error = nil
        notice = nil
        extractedJSON = ""

        let task = Task { @MainActor in
            await runExtraction(on: img, allowCloud: allowCloud, generation: currentGeneration)
        }
        scanSession.registerTask(task, for: currentGeneration)
    }

    @MainActor
    func cancelExtraction() {
        scanSession.cancelActiveScan()
        if isLoading {
            isLoading = false
        }
    }

    @MainActor
    private func runExtraction(on img: UIImage, allowCloud: Bool, generation: UInt64) async {
        defer {
            if scanSession.finishScan(for: generation) {
                isLoading = false
            }
        }

        let outcome = await scanSession.executeExtraction(
            image: img,
            allowCloud: allowCloud,
            generation: generation
        )

        guard scanSession.generation == generation else { return }

        switch outcome {
        case .cloudSuccess(let json):
            Task { await ExportArtifactStore.shared.purgeAllTemporaryFiles() }
            extractedJSON = json
            error = nil
            notice = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .localSuccess(let json, let showFallbackNotice):
            Task { await ExportArtifactStore.shared.purgeAllTemporaryFiles() }
            extractedJSON = json
            error = nil
            notice = L10n.t(showFallbackNotice ? "notice.local_fallback" : "notice.local_only")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .failure(let message):
            error = message
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .cancelledOrSuperseded:
            break
        }
    }
}
