import SwiftUI
import UniformTypeIdentifiers

struct ExportPanel: View {
    let json: String
    let image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("export.title"))
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.purple)
                .neonGlow(Theme.purple, radius: 4)

            HStack(spacing: 10) {
                ExportNeonButton(title: L10n.t("export.pdf"), icon: "doc.richtext", items: buildPDF())
                ExportNeonButton(title: L10n.t("export.png"), icon: "photo", items: buildPNG())
                ExportNeonButton(title: L10n.t("export.json"), icon: "curlybraces", items: buildJSON())
                ExportNeonButton(title: L10n.t("export.txt"), icon: "doc.plaintext", items: buildTXT())
            }
            .disabled(image == nil)
            .opacity(image == nil ? 0.3 : 1)
        }
        .padding(16)
        .glassCard(borderColor: Theme.purple.opacity(0.4))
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

struct ExportNeonButton: View {
    let title: String
    let icon: String
    let items: [Any]

    var body: some View {
        if items.isEmpty {
            Button {} label: {
                VStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 18))
                    Text(title)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(Theme.muted)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.border, lineWidth: 1)
                }
            }
            .disabled(true)
        } else {
            ShareLink(title, items: items)
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(Theme.cyan)
                .background(Theme.cyan.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.cyan.opacity(0.5), lineWidth: 1)
                }
                .neonGlow(Theme.cyan, radius: 3)
        }
    }
}
