import Foundation
import UIKit

struct KimiClient {
    let apiKey: String
    let baseURL: URL
    let model: String

    struct VisionResult: Decodable {
        let text: String
    }

    func extract(from image: UIImage, prompt: String) async throws -> String {
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            throw URLError(.cannotDecodeRawData)
        }
        let b64 = data.base64EncodedString()

        let payload: [String: Any] = [
            "model": model,
            "messages": [
                [
                    "role": "system",
                    "content": "You are a precise document extraction engine. Return ONLY valid JSON, no markdown."
                ],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]]
                    ]
                ]
            ],
            "temperature": 0.0
        ]

        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (dataOut, _) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: dataOut) as? [String: Any]
        let choices = json?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let content = message?["content"] as? String
        return content ?? ""
    }
}
