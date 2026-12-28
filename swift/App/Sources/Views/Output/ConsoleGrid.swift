import SwiftUI
import LoblollyPostgres

/// A result set inside the console scrollback.
///
/// Not `ResultTable`: that one owns its panel, pages, and keeps selection.
/// Console output is a transcript -- it scrolls past, it is read once, and it
/// has to sit inline among other entries. Same measurements, much less
/// machinery.
struct ConsoleGrid: View {
    @Environment(\.theme) private var theme
    let result: QueryResult

    private var widths: [CGFloat] { result.columnWidths }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(theme.separator).frame(height: 1)
            ForEach(Array(result.rows.enumerated()), id: \.offset) { index, row in
                self.row(row, isAlternate: index.isMultiple(of: 2))
            }
        }
        .background(theme.panelAlt.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
    }

    private var header: some View {
        HStack(spacing: 0) {
            ForEach(Array(result.columns.enumerated()), id: \.offset) { index, name in
                Text(name)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(width: width(index), height: 19, alignment: .leading)
            }
        }
    }

    private func row(_ values: [String?], isAlternate: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                cell(value)
                    .padding(.horizontal, 8)
                    .frame(width: width(index), height: 17, alignment: .leading)
            }
        }
        .background(isAlternate ? Color.clear : theme.panelAlt.opacity(0.4))
    }

    @ViewBuilder
    private func cell(_ value: String?) -> some View {
        if let value {
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .textSelection(.enabled)
        } else {
            Text(QueryResult.nullPlaceholder)
                .font(.system(size: 10.5, design: .monospaced).italic())
                .foregroundStyle(theme.textTertiary)
        }
    }

    private func width(_ index: Int) -> CGFloat {
        widths.indices.contains(index) ? widths[index] : 120
    }
}

/// `\x` output: one field per line, for rows too wide to read across.
struct ConsoleExpandedRows: View {
    @Environment(\.theme) private var theme
    let result: QueryResult

    /// Wide enough for the longest column name, so the values line up.
    private var labelWidth: CGFloat {
        let longest = result.columns.reduce(0) { max($0, $1.count) }
        return min(max(CGFloat(longest) * 6.7 + 8, 70), 220)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(result.rows.enumerated()), id: \.offset) { index, row in
                VStack(alignment: .leading, spacing: 1) {
                    Text("— \(index + 1) —")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(theme.textTertiary)
                    ForEach(Array(result.columns.enumerated()), id: \.offset) { column, name in
                        HStack(alignment: .top, spacing: 6) {
                            Text(name)
                                .foregroundStyle(theme.textSecondary)
                                .frame(width: labelWidth, alignment: .leading)
                            value(column < row.count ? row[column] : nil)
                        }
                    }
                }
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
    }

    @ViewBuilder
    private func value(_ text: String?) -> some View {
        if let text {
            Text(text)
                .foregroundStyle(theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(QueryResult.nullPlaceholder)
                .italic()
                .foregroundStyle(theme.textTertiary)
        }
    }
}
