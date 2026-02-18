import Foundation
import SwiftUI

extension RootView {
    @MainActor
    func extract() async {
        guard let img = cropped ?? image else { return }
        isLoading = true
        error = nil
        extractedJSON = ""

        guard let apiKey = Bundle.main.object(forInfoDictionaryKey: "KIMI_API_KEY") as? String,
              !apiKey.isEmpty, apiKey != "YOUR_KEY_HERE" else {
            error = "Missing KIMI_API_KEY in Info.plist"
            isLoading = false
            return
        }

        let client = KimiClient(
            apiKey: apiKey,
            baseURL: URL(string: "https://api.moonshot.ai/v1")!,
            model: "moonshot-v1-128k-vision-preview"
        )

        do {
            let json = try await client.extract(from: img, prompt: ExtractionPrompt.general)
            extractedJSON = json
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}
