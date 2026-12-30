import SwiftUI

struct ScanReader: View {
    let result: PresentedScanResult
    let image: UIImage
    let wide: Bool
    let notice: String?
    @State private var expanded = false
    @ScaledMetric(relativeTo: .body) private var columnWidth = 170

    var body: some View {
        let columns = wide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let notice {
                    Label(notice, systemImage: "iphone")
                        .font(.callout)
                        .padding(16)
                        .scanCard()
                }
                columns {
                    if wide && result.transcription != nil {
                        details
                            .frame(width: 260)
                    } else if result.transcription != nil {
                        DisclosureGroup(isExpanded: $expanded) {
                            details.padding(.top, 12)
                        } label: {
                            Label(L10n.t("result.details"), systemImage: "doc.text.magnifyingglass")
                                .font(.headline)
                                .frame(minHeight: 44)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .scanCard()
                    } else {
                        details
                    }
                    if let text = result.transcription {
                        transcript(text)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: wide ? 1000 : 680)
            .frame(maxWidth: .infinity)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 245)
                .accessibilityLabel(L10n.t("result.image"))
            ForEach(result.details) { field in
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(field.label).font(.subheadline).foregroundStyle(Theme.muted)
                    Text(field.value).font(.body.weight(.medium)).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scanCard()
    }

    private func transcript(_ text: String) -> some View {
        let blocks = ReadingBlock.parse(text)
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .text(let paragraph):
                    Text(verbatim: paragraph)
                        .font(.body)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                case .table(let rows):
                    table(rows)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scanCard()
    }

    /// Wraps the longest column so every column stays visible; scrolls sideways only when that is not enough.
    private func table(_ rows: [[String]]) -> some View {
        let font = UIFont.preferredFont(forTextStyle: .body)
        let count = rows.map(\.count).max() ?? 0
        let widths = (0 ..< count).map { column in
            rows.map { column < $0.count ? ($0[column] as NSString).size(withAttributes: [.font: font]).width : 0 }.max() ?? 0
        }
        let longest = widths.indices.max { widths[$0] < widths[$1] } ?? 0
        let wrapped = min(widths.isEmpty ? 0 : widths[longest], font.pointSize * 6)
        let needed = widths.enumerated().reduce(wrapped) { $0 + ($1.offset == longest ? 0 : $1.element.rounded(.up) + 14) }
        return ViewThatFits(in: .horizontal) {
            grid(rows) { cell, column in
                cell.fixedSize(horizontal: column != longest, vertical: true)
            }
            .frame(idealWidth: needed, maxWidth: .infinity, alignment: .leading)
            ScrollView(.horizontal) {
                grid(rows) { cell, _ in
                    cell.frame(maxWidth: columnWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 6)
            }
            .scrollIndicators(.visible)
            .scrollIndicatorsFlash(onAppear: true)
        }
    }

    private func grid<Cell: View>(_ rows: [[String]], @ViewBuilder cell: @escaping (Text, Int) -> Cell) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        cell(Text(verbatim: rows[row][column]).font(.body.monospacedDigit()), column)
                            .padding(.vertical, 10)
                            .textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
                Divider().gridCellUnsizedAxes(.horizontal)
            }
        }
    }
}
