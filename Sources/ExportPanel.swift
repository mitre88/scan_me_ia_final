import CoreImage
import SwiftUI

struct ExportPanel: View {
    let json: String
    let image: UIImage?

    private var scannedDocumentImage: UIImage? {
        guard let image else { return nil }
        return image.scannedDocumentImage() ?? image
    }

    private var pdfURL: URL? { makePDFURL() }
    private var pngURL: URL? { makePNGURL() }
    private var jsonURL: URL? { makeJSONURL() }
    private var txtURL: URL? { makeTXTURL() }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2)
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                exportButton(title: L10n.t("export.pdf"), icon: "doc.richtext", url: pdfURL)
                exportButton(title: L10n.t("export.png"), icon: "photo", url: pngURL)
                if !json.isEmpty {
                    exportButton(title: L10n.t("export.txt"), icon: "doc.plaintext", url: txtURL)
                    exportButton(title: L10n.t("export.json"), icon: "curlybraces", url: jsonURL)
                }
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private func exportButton(title: String, icon: String, url: URL?) -> some View {
        if let url {
            ShareLink(item: url) {
                exportLabel(title: title, icon: icon, isEnabled: true)
            }
            .buttonStyle(.plain)
        } else {
            exportLabel(title: title, icon: icon, isEnabled: false)
        }
    }

    private func exportLabel(title: String, icon: String, isEnabled: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 68)
            .scanCard(cornerRadius: 14)
            .foregroundStyle(isEnabled ? Theme.ink : Theme.muted)
    }

    private func makePNGURL() -> URL? {
        guard let document = scannedDocumentImage,
              let data = document.pngData() else {
            return nil
        }
        return writeTempFile(name: "scan.png", data: data)
    }

    private func makePDFURL() -> URL? {
        guard let document = scannedDocumentImage else { return nil }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: document.size))
        let data = renderer.pdfData { context in
            context.beginPage()
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: document.size))
            document.draw(in: CGRect(origin: .zero, size: document.size))
        }
        return writeTempFile(name: "scan.pdf", data: data)
    }

    private func makeJSONURL() -> URL? {
        guard !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return writeTempFile(name: "scan.json", data: data)
    }

    private func makeTXTURL() -> URL? {
        let text = ResultRegexFormatter.present(from: json).copyText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = text.data(using: .utf8) else {
            return nil
        }
        return writeTempFile(name: "scan.txt", data: data)
    }

    private func writeTempFile(name: String, data: Data) -> URL? {
        let directory = FileManager.default.temporaryDirectory
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = directory.appendingPathComponent("scanmeia-\(stamp)-\(name)")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

extension UIImage {
    func scannedDocumentImage() -> UIImage? {
        guard let inputImage = CIImage(image: self) else { return nil }
        let context = CIContext(options: nil)

        guard let monochrome = CIFilter(name: "CIPhotoEffectNoir"),
              let controls = CIFilter(name: "CIColorControls") else {
            return nil
        }

        monochrome.setValue(inputImage, forKey: kCIInputImageKey)
        guard let monochromeOutput = monochrome.outputImage else {
            return nil
        }

        controls.setValue(monochromeOutput, forKey: kCIInputImageKey)
        controls.setValue(1.18, forKey: kCIInputContrastKey)
        controls.setValue(0.02, forKey: kCIInputBrightnessKey)
        controls.setValue(0.0, forKey: kCIInputSaturationKey)

        guard let output = controls.outputImage,
              let cgImage = context.createCGImage(output, from: output.extent) else {
            return nil
        }

        return UIImage(cgImage: cgImage, scale: scale, orientation: imageOrientation)
    }
}
