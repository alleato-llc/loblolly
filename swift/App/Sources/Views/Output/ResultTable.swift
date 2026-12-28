import SwiftUI
import LoblollyEngine
import LoblollyPostgres

/// The returned rows, as a table that fills its panel.
///
/// Hand-built rather than a SwiftUI `Table`, for two reasons that both come
/// from the columns being unknown until the query has run: `Table` wants its
/// columns declared statically, and every cell here is one monospaced string,
/// which means widths can be measured arithmetically rather than laid out
/// twice.
struct ResultTable: View {
    @Environment(\.theme) private var theme
    @Environment(Preferences.self) private var preferences

    let result: QueryResult

    /// Column widths, seeded from the content and then owned by the user once
    /// they drag a divider. Keyed by the column list so a different query
    /// starts from its own measurements rather than the last one's.
    @State private var widths: [CGFloat] = []
    @State private var selection: Set<Int> = []
    @State private var page = 0

    @AppStorage("dev.loblolly.resultRowHeight") private var rowHeight = 20.0

    private var pageCount: Int { result.pageCount(size: preferences.resultPageSize) }
    private var visibleRows: [(offset: Int, row: [String?])] {
        result.page(page, size: preferences.resultPageSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            table
            Divider()
            footer
        }
        .onAppear(perform: resetLayout)
        .onChange(of: result) { _, _ in resetLayout() }
        .onChange(of: preferences.resultPageSize) { _, _ in page = 0 }
        .copyable(copyPayload())
    }

    private func resetLayout() {
        widths = result.columnWidths
        selection = []
        page = 0
    }

    // MARK: - Table

    private var table: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(visibleRows, id: \.offset) { entry in
                        row(entry.offset, entry.row)
                    }
                } header: {
                    headerRow
                }
            }
            // The grid is as wide as its columns, but the *panel* is usually
            // wider. Filling it means the striping and the header run to the
            // edge instead of stopping in the middle of an empty pane.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(result.columns.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 0) {
                    Text(name)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(width: width(index), alignment: .leading)
                    divider(after: index)
                }
                .help(name)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 23)
        .background(theme.panelAlt)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// The draggable edge between two columns. Two points wide with a wider
    /// hit area, the way every other table does it.
    private func divider(after index: Int) -> some View {
        Rectangle()
            .fill(theme.separator)
            .frame(width: 1)
            .overlay {
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { drag in
                                resize(index, by: drag.translation.width)
                            })
            }
    }

    private func resize(_ index: Int, by delta: CGFloat) {
        guard widths.indices.contains(index) else { return }
        // Applied to the width as it was when the drag started would be
        // smoother, but SwiftUI hands us a cumulative translation each frame,
        // so tracking the base per drag costs more state than the jitter is
        // worth at these sizes.
        widths[index] = max(44, widths[index] + delta / 12)
    }

    private func width(_ index: Int) -> CGFloat {
        widths.indices.contains(index) ? widths[index] : 120
    }

    private func row(_ index: Int, _ values: [String?]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(values.enumerated()), id: \.offset) { column, value in
                HStack(spacing: 0) {
                    cell(value)
                        .padding(.horizontal, 9)
                        .frame(width: width(column), height: rowHeight, alignment: .leading)
                    Rectangle().fill(theme.separator.opacity(0.4)).frame(width: 1)
                }
            }
            Spacer(minLength: 0)
        }
        .background(background(index))
        .contentShape(Rectangle())
        .onTapGesture { toggle(index) }
        .contextMenu { rowMenu(index) }
    }

    private func background(_ index: Int) -> Color {
        if selection.contains(index) { return theme.accent.opacity(0.22) }
        return index.isMultiple(of: 2) ? .clear : theme.panelAlt.opacity(0.5)
    }

    /// NULL is drawn differently from the empty string on purpose: they are
    /// different values, and a grid that renders both as blank is hiding the
    /// distinction Postgres was careful to make.
    @ViewBuilder
    private func cell(_ value: String?) -> some View {
        if let value {
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(rowHeight > 34 ? 3 : 1)
                .textSelection(.enabled)
        } else {
            Text(QueryResult.nullPlaceholder)
                .font(.system(size: 10.5, design: .monospaced).italic())
                .foregroundStyle(theme.textTertiary)
        }
    }

    // MARK: - Selection and copying

    private func toggle(_ index: Int) {
        if selection.contains(index) {
            selection.remove(index)
        } else {
            selection.insert(index)
        }
    }

    /// What ⌘C puts on the clipboard: the selection if there is one, the
    /// current page otherwise.
    private func copyPayload() -> [String] {
        [result.tabSeparated(rowIndices: rowsToCopy(), includeHeader: true)]
    }

    private func rowsToCopy() -> [Int] {
        result.copyTargets(selection: selection, page: visibleRows.map(\.offset))
    }

    @ViewBuilder
    private func rowMenu(_ index: Int) -> some View {
        Button("Copy Row") { copy(result.tabSeparated(rowIndices: [index], includeHeader: false)) }
        Button(selection.isEmpty ? "Copy Page" : "Copy Selection") {
            copy(result.tabSeparated(rowIndices: rowsToCopy(), includeHeader: true))
        }
        Button("Copy All \(result.rows.count) Rows") {
            copy(result.tabSeparated(rowIndices: result.allRowIndices, includeHeader: true))
        }
        Divider()
        Button("Select All on Page") { selection = Set(visibleRows.map(\.offset)) }
        Button("Clear Selection") { selection = [] }
            .disabled(selection.isEmpty)
        Divider()
        Button("Fit Columns to Contents") { widths = result.columnWidths }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            pager

            Spacer()

            if !selection.isEmpty {
                Text("\(selection.count) selected")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.accent)
            }

            rowHeightControl
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(theme.panelAlt.opacity(0.6))
    }

    @ViewBuilder
    private var pager: some View {
        let size = preferences.resultPageSize
        let shown = visibleRows

        HStack(spacing: 6) {
            Button { page = 0 } label: { Image(systemName: "chevron.left.2") }
                .disabled(page == 0)
            Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left") }
                .disabled(page == 0)

            Text(shown.isEmpty
                 ? "no rows"
                 : "\((shown.first?.offset ?? 0) + 1)–\((shown.last?.offset ?? 0) + 1) "
                   + "of \(result.rows.count)\(result.isTruncated ? "+" : "")")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(theme.textSecondary)
                .frame(minWidth: 130)

            Button { page = min(pageCount - 1, page + 1) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(page >= pageCount - 1)
            Button { page = pageCount - 1 } label: { Image(systemName: "chevron.right.2") }
                .disabled(page >= pageCount - 1)

            if pageCount > 1 {
                Text("page \(page + 1)/\(pageCount)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
            }

            Picker("", selection: Bindable(preferences).resultPageSize) {
                ForEach(Preferences.pageSizeChoices, id: \.self) { choice in
                    Text("\(choice)/page").tag(choice)
                }
            }
            .labelsHidden()
            .controlSize(.mini)
            .fixedSize()
            .help("Rows per page")

            if result.isTruncated {
                Text("fetch capped")
                    .font(.system(size: 9.5))
                    .foregroundStyle(theme.color(for: .moderate))
                    .help("Reading stopped at the fetch limit in Settings ▸ Running. "
                          + "The rows were collected in one pass inside a transaction "
                          + "that has since been rolled back, so later pages cannot be "
                          + "fetched on demand.")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 9))
        .foregroundStyle(theme.textSecondary)
    }

    private var rowHeightControl: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.and.down")
                .font(.system(size: 8))
                .foregroundStyle(theme.textTertiary)
            Slider(value: $rowHeight, in: 16...44, step: 2)
                .controlSize(.mini)
                .frame(width: 70)
        }
        .help("Row height")
    }
}
