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
    private var hasExportableData: Bool { pdfURL != nil || pngURL != nil || jsonURL != nil || txtURL != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("export.title"))
                        .font(.system(.headline, design: .default).weight(.semibold))
                    Text(hasExportableData ? L10n.t("export.ready") : L10n.t("export.empty"))
                        .font(.system(.caption, design: .default))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }

            HStack(spacing: 10) {
                exportButton(title: L10n.t("export.pdf"), icon: "doc.richtext", url: pdfURL)
                exportButton(title: L10n.t("export.png"), icon: "photo", url: pngURL)
                exportButton(title: L10n.t("export.json"), icon: "curlybraces", url: jsonURL)
                exportButton(title: L10n.t("export.txt"), icon: "doc.plaintext", url: txtURL)
            }
        }
        .padding(16)
        .scanCard(cornerRadius: 22)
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
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .default))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isEnabled ? Color.white : Color.white.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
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
