import Foundation
import UIKit

struct KimiClient {
    let supabaseURL: URL
    let anonKey: String
    let functionName: String

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 16
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    private static let maxImageDimension: CGFloat = 1_600
    private static let preferredImageBytes = 1_800_000

    init(supabaseURL: URL, anonKey: String, functionName: String = "kimi-extract") {
        self.supabaseURL = supabaseURL
        self.anonKey = anonKey
        self.functionName = functionName
    }

    enum ClientError: LocalizedError {
        case invalidImageData
        case invalidResponse
        case server(statusCode: Int, message: String)
        case emptyOutput
        case network(URLError)

        var errorDescription: String? {
            switch self {
            case .invalidImageData:
                return L10n.t("error.api.invalid_image")
            case .invalidResponse:
                return L10n.t("error.api.invalid_response")
            case .server(let statusCode, let message):
                return "\(L10n.t("error.api.server_prefix")) \(statusCode): \(message)"
            case .emptyOutput:
                return L10n.t("error.api.empty_output")
            case .network(let urlError):
                return urlError.localizedDescription
            }
        }
    }

    func extract(from image: UIImage, prompt: String) async throws -> String {
        let data = try preparedImageData(from: image)
        let dataURL = "data:image/jpeg;base64,\(data.base64EncodedString())"
        return try await requestExtraction(prompt: prompt, dataURL: dataURL)
    }

    private func preparedImageData(from image: UIImage) throws -> Data {
        let resized = image
            .normalizedImage()
            .resized(maxDimension: Self.maxImageDimension)

        let qualities: [CGFloat] = [0.82, 0.72, 0.62, 0.52]
        var lastData: Data?

        for quality in qualities {
            guard let data = resized.jpegData(compressionQuality: quality) else {
                continue
            }
            lastData = data
            if data.count <= Self.preferredImageBytes {
                return data
            }
        }

        if let lastData {
            return lastData
        }
        throw ClientError.invalidImageData
    }

    private func requestExtraction(prompt: String, dataURL: String) async throws -> String {
        let payload: [String: Any] = [
            "prompt": prompt,
            "imageDataURL": dataURL
        ]

        let endpoint = supabaseURL
            .appendingPathComponent("functions")
            .appendingPathComponent("v1")
            .appendingPathComponent(functionName)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 16
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(anonKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let dataOut: Data
        let response: URLResponse
        do {
            (dataOut, response) = try await Self.session.data(for: request)
        } catch let error as URLError {
            throw ClientError.network(error)
        } catch {
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }

        guard (200 ... 299).contains(http.statusCode) else {
            let message = Self.serverMessage(from: dataOut) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw ClientError.server(statusCode: http.statusCode, message: message)
        }

        guard let output = Self.extractText(from: dataOut), !output.isEmpty else {
            throw ClientError.emptyOutput
        }
        return output
    }

    private static func serverMessage(from data: Data) -> String? {
        guard let jsonObject = try? JSONSerialization.jsonObject(with: data),
              let dict = jsonObject as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return raw?.isEmpty == true ? nil : raw
        }

        if let error = dict["error"] as? [String: Any],
           let message = error["message"] as? String,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let message = dict["message"] as? String,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return nil
    }

    private static func extractText(from data: Data) -> String? {
        guard let jsonObject = try? JSONSerialization.jsonObject(with: data),
              let dict = jsonObject as? [String: Any] else {
            return String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let choices = dict["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] {
            return contentText(from: content)
        }

        if let outputText = dict["output_text"] as? String,
           !outputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let text = dict["text"] as? String,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return nil
    }

    private static func contentText(from content: Any) -> String? {
        if let string = content as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        if let array = content as? [[String: Any]] {
            let combined = array.compactMap { item -> String? in
                if let text = item["text"] as? String {
                    return text
                }
                return nil
            }.joined(separator: "\n")
            let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        return nil
    }
}

private extension UIImage {
    func normalizedImage() -> UIImage {
        guard imageOrientation != .up else { return self }
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        draw(in: CGRect(origin: .zero, size: size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return normalized ?? self
    }

    func resized(maxDimension: CGFloat) -> UIImage {
        let currentMax = max(size.width, size.height)
        guard currentMax > maxDimension else { return self }
        let ratio = maxDimension / currentMax
        let targetSize = CGSize(width: size.width * ratio, height: size.height * ratio)

        UIGraphicsBeginImageContextWithOptions(targetSize, false, 1)
        draw(in: CGRect(origin: .zero, size: targetSize))
        let resized = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return resized ?? self
    }
}
