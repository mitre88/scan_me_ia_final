import SwiftUI

struct ExportPanel: View {
    let json: String
    let image: UIImage?
    var notice: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let snapshot = ExportSnapshot(image: image, json: json, notice: notice)
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2)
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                exportButton(.pdf, icon: "doc.richtext", isEnabled: snapshot.canExportImage,
                             item: PDFExportTransferable(snapshot: snapshot))
                exportButton(.png, icon: "photo", isEnabled: snapshot.canExportImage,
                             item: PNGExportTransferable(snapshot: snapshot))
                if snapshot.canExportJSON {
                    exportButton(.txt, icon: "doc.plaintext", isEnabled: snapshot.canExportTXT,
                                 item: TXTExportTransferable(snapshot: snapshot))
                    exportButton(.json, icon: "curlybraces", isEnabled: true,
                                 item: JSONExportTransferable(snapshot: snapshot))
                }
            }
            .padding(20)
        }
    }

    private func exportButton<Item: Transferable>(
        _ format: ExportFormat, icon: String, isEnabled: Bool, item: Item
    ) -> some View {
        ShareLink(item: item, preview: SharePreview(format.fileName)) {
            Label(L10n.t("export.\(format.rawValue)"), systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 68)
                .scanCard(cornerRadius: 14)
                .foregroundStyle(isEnabled ? Theme.ink : Theme.muted)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

extension UIImage {
    func scannedDocumentImage() -> UIImage? {
        DocumentImagePipeline.scannedDocumentImage(from: self)
    }
}
