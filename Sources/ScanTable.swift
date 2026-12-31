import SwiftUI

/// Measure the actual, uncompressed grid, including the current font and digit widths.
/// Fall back to labelled rows when the entire grid cannot fit.
struct ScanTable: View {
    let rows: [[String]]
    /// Local reading leaves a cell empty when it is unsure. The cloud leaves it empty
    /// when the paper is blank and writes [?] for what it cannot read.
    var marksUnread = false

    private var unreadMark: String { marksUnread ? L10n.t("table.cell.unread") : "" }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid.fixedSize(horizontal: true, vertical: true)
            stacked
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var grid: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        let value = rows[row][column]
                        Text(verbatim: value.isEmpty ? unreadMark : value)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(value.isEmpty ? Theme.muted : Theme.ink)
                            .fixedSize()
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
                        Text(verbatim: Self.line(body[row], column: column, header: header, unreadMark: unreadMark))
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

    /// A text-only table may have no header. Never drop its first record.
    static func header(of rows: [[String]]) -> [String]? {
        guard rows.count > 1, let first = rows.first,
              first.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isNumber) }),
              rows.allSatisfy({ $0.count == first.count }),
              rows.dropFirst().contains(where: { row in row.contains { $0.contains(where: \.isNumber) } })
        else { return nil }
        return first
    }

    static func line(_ row: [String], column: Int, header: [String]?, unreadMark: String = "") -> String {
        let value = row[column].isEmpty ? unreadMark : row[column]
        guard let header, header.indices.contains(column) else { return value }
        return "\(header[column]): \(value)"
    }
}
