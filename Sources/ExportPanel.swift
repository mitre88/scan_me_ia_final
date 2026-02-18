import SwiftUI
import UniformTypeIdentifiers

struct ExportPanel: View {
    let json: String
    let image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("export.title"))
                .font(.system(size: 16, weight: .semibold))

            HStack(spacing: 12) {
                ShareButton(title: L10n.t("export.pdf"), items: buildPDF())
                ShareButton(title: L10n.t("export.png"), items: buildPNG())
                ShareButton(title: L10n.t("export.json"), items: buildJSON())
                ShareButton(title: L10n.t("export.txt"), items: buildTXT())
            }
            .disabled(image == nil)
            .opacity(image == nil ? 0.5 : 1)
        }
        .padding(12)
        .background(Theme.card)
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func buildPNG() -> [Any] {
        guard let image, let data = image.pngData() else { return [] }
        return [data]
    }

    private func buildPDF() -> [Any] {
        guard let image else { return [] }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: image.size.width, height: image.size.height))
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        return [data]
    }

    private func buildJSON() -> [Any] {
        guard !json.isEmpty else { return [] }
        return [json]
    }

    private func buildTXT() -> [Any] {
        guard !json.isEmpty else { return [] }
        return [json]
    }
}

struct ShareButton: View {
    let title: String
    let items: [Any]

    var body: some View {
        if items.isEmpty {
            Button(title) {}
                .buttonStyle(.bordered)
                .disabled(true)
        } else {
            ShareLink(title, items: items)
                .buttonStyle(.bordered)
        }
    }
}
