import Foundation
import StoreKit
import UIKit

/// Sends a document to the ScanMeIA server, which holds the AI provider keys.
struct CloudClient {
    enum ClientError: Error {
        case invalidImage
        case unauthorized
        case server(statusCode: Int)
        case invalidResponse
    }

    private static let maxImageDimension: CGFloat = 1_600
    private static let preferredImageBytes = 1_800_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    private static var endpoint: URL {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "SCAN_API_URL"), let url = URL(string: override) {
            return url
        }
        #endif
        return URL(string: "https://scanmeia.vercel.app/api/extract")!
    }

    private struct Payload: Encodable {
        let image: String
        let media_type = "image/jpeg"
        let locale: String
    }

    /// Returns the extracted fields as JSON text.
    func extract(from image: UIImage, locale: String) async throws -> String {
        guard let imageData = Self.preparedImageData(from: image) else {
            throw ClientError.invalidImage
        }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(try await Self.accessToken())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            Payload(image: imageData.base64EncodedString(), locale: locale)
        )

        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw http.statusCode == 401 ? ClientError.unauthorized : ClientError.server(statusCode: http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let document = object["document"] as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys]) else {
            throw ClientError.invalidResponse
        }
        return String(decoding: json, as: UTF8.self)
    }

    /// The app transaction is signed by Apple, so the server can check that the call comes from a real copy of the app.
    private static func accessToken() async throws -> String {
        #if DEBUG
        if let token = UserDefaults.standard.string(forKey: "SCAN_DEV_TOKEN") {
            return token
        }
        #endif
        return try await AppTransaction.shared.jwsRepresentation
    }

    private static func preparedImageData(from image: UIImage) -> Data? {
        let resized = image.resized(maxDimension: maxImageDimension)
        var smallest: Data?
        for quality in [0.82, 0.72, 0.62, 0.52] {
            guard let data = resized.jpegData(compressionQuality: quality) else { continue }
            if data.count <= preferredImageBytes { return data }
            smallest = data
        }
        return smallest
    }
}

private extension UIImage {
    /// Redraws the image upright, in pixels, and no larger than the given side.
    func resized(maxDimension: CGFloat) -> UIImage {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let ratio = min(1, maxDimension / max(pixels.width, pixels.height, 1))
        let target = CGSize(width: (pixels.width * ratio).rounded(), height: (pixels.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
