import CoreImage
import SwiftUI

struct ExportPanel: View {
    let json: String
    let image: UIImage?

    var body: some View {
        let snapshot = ExportSnapshot(image: image, json: json)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("export.title"))
                        .font(.system(.headline, design: .default).weight(.semibold))
                    Text(snapshot.hasExportableData ? L10n.t("export.ready") : L10n.t("export.empty"))
                        .font(.system(.caption, design: .default))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }

            HStack(spacing: 10) {
                exportButton(
                    title: L10n.t("export.pdf"),
                    icon: "doc.richtext",
                    isEnabled: snapshot.canExportImage,
                    item: PDFExportTransferable(snapshot: snapshot),
                    previewName: ExportFormat.pdf.fileName
                )
                exportButton(
                    title: L10n.t("export.png"),
                    icon: "photo",
                    isEnabled: snapshot.canExportImage,
                    item: PNGExportTransferable(snapshot: snapshot),
                    previewName: ExportFormat.png.fileName
                )
                exportButton(
                    title: L10n.t("export.json"),
                    icon: "curlybraces",
                    isEnabled: snapshot.canExportJSON,
                    item: JSONExportTransferable(snapshot: snapshot),
                    previewName: ExportFormat.json.fileName
                )
                exportButton(
                    title: L10n.t("export.txt"),
                    icon: "doc.plaintext",
                    isEnabled: snapshot.canExportTXT,
                    item: TXTExportTransferable(snapshot: snapshot),
                    previewName: ExportFormat.txt.fileName
                )
            }
        }
        .padding(16)
        .scanCard(cornerRadius: 22)
        .onChange(of: snapshot.token) { _, newToken in
            Task {
                await ExportArtifactStore.shared.invalidateIfDifferent(from: newToken)
            }
        }
        .onDisappear {
            Task {
                await ExportArtifactStore.shared.purgeAllTemporaryFiles()
            }
        }
    }

    @ViewBuilder
    private func exportButton<Item: Transferable>(
        title: String,
        icon: String,
        isEnabled: Bool,
        item: Item,
        previewName: String
    ) -> some View {
        if isEnabled {
            ShareLink(item: item, preview: SharePreview(previewName)) {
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
}

extension UIImage {
    func scannedDocumentImage() -> UIImage? {
        DocumentImagePipeline.scannedDocumentImage(from: self)
    }
}
