import SwiftUI

/// Shows a scanned table without hiding any value. The longest column wraps so the others keep their full width.
/// When even that does not fit, each row becomes a list of labelled values.
struct ScanTable: View {
    let rows: [[String]]
    @Environment(\.dynamicTypeSize) private var typeSize

    private let spacing: CGFloat = 12

    var body: some View {
        let font = UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        )
        let count = rows.map(\.count).max() ?? 0
        let widths = (0 ..< count).map { column in
            rows.map { column < $0.count ? ($0[column] as NSString).size(withAttributes: [.font: font]).width : 0 }.max() ?? 0
        }
        let longest = widths.indices.max { widths[$0] < widths[$1] } ?? 0
        let others = widths.indices.filter { $0 != longest }.reduce(CGFloat.zero) { $0 + widths[$1].rounded(.up) + spacing + 1 }
        let needed = others + min(widths.isEmpty ? 0 : widths[longest], font.pointSize * 5)
        ViewThatFits(in: .horizontal) {
            grid(longest: longest)
                .frame(idealWidth: needed, maxWidth: .infinity, alignment: .leading)
            stacked
        }
    }

    private func grid(longest: Int) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: spacing, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        Text(verbatim: rows[row][column])
                            .font(.body.monospacedDigit())
                            .fixedSize(horizontal: column != longest, vertical: true)
                            .padding(.vertical, 10)
                            .textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
                Divider().gridCellUnsizedAxes(.horizontal)
            }
        }
    }

    private var stacked: some View {
        let header = Self.header(of: rows)
        let body = header == nil ? rows : Array(rows.dropFirst())
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(body.indices, id: \.self) { row in
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(body[row].indices, id: \.self) { column in
                        Text(verbatim: Self.line(body[row], column: column, header: header))
                            .font(column == 0 ? .body.weight(.semibold) : .body.monospacedDigit())
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
                Divider()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The first row names the columns when it has no numbers and covers every other row.
    static func header(of rows: [[String]]) -> [String]? {
        guard rows.count > 1, let first = rows.first,
              first.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isNumber) }),
              rows.allSatisfy({ $0.count <= first.count }) else { return nil }
        return first
    }

    static func line(_ row: [String], column: Int, header: [String]?) -> String {
        guard column > 0, let header else { return row[column] }
        return "\(header[column]): \(row[column])"
    }
}
