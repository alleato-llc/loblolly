import SwiftUI
import LoblollyEngine

/// The bottom panel: what the statement returned, and what the server said.
///
/// Two tabs because they answer two different questions. "Did this query do
/// what I meant?" is a question about rows; "what exactly did the planner
/// report?" is a question about the JSON. The analysis in the other panes is
/// an interpretation of the second, and having the source next to it is what
/// makes the interpretation checkable.
struct ResultsPane: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    enum Tab: String, CaseIterable, Identifiable {
        case results = "Results"
        case plan = "Plan JSON"
        var id: String { rawValue }
    }

    @AppStorage("dev.loblolly.resultsTab") private var tabRaw = Tab.results.rawValue
    @AppStorage("dev.loblolly.resultsExpanded") private var isExpanded = false

    private var tab: Tab { Tab(rawValue: tabRaw) ?? .results }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isExpanded {
                Divider()
                content
            }
        }
        .background(theme.panel)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                    Text("OUTPUT")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(theme.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Picker("", selection: Binding(
                    get: { tab },
                    set: { tabRaw = $0.rawValue })
                ) {
                    ForEach(Tab.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .fixedSize()
            }

            Spacer()
            status
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var status: some View {
        switch tab {
        case .results:
            if let result = model.queryResult, !result.isEmpty {
                HStack(spacing: 8) {
                    Text(result.isTruncated
                         ? "first \(result.rows.count) rows"
                         : "\(result.rows.count) row\(result.rows.count == 1 ? "" : "s")")
                    Text(Fmt.duration(result.duration))
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(theme.textTertiary)
            }
        case .plan:
            if model.planJSON != nil {
                Button("Copy") { copyPlan() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(theme.accent)
            }
        }
    }

    private func copyPlan() {
        guard let text = model.planJSONForDisplay else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .results:
            if let result = model.queryResult, !result.isEmpty {
                ResultGrid(result: result)
            } else {
                placeholder(model.resultAbsence.message)
            }
        case .plan:
            if let json = model.planJSONForDisplay {
                ScrollView([.horizontal, .vertical]) {
                    Text(json)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(theme.textPrimary)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                placeholder("Run a query to see what the server returned.")
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// The rows themselves.
///
/// Hand-built rather than a `Table`, because the columns are not known until
/// the query has run and every cell here is one monospaced string -- which
/// also means the widths can be measured arithmetically instead of laid out
/// twice. See `QueryResult.columnWidths`.
private struct ResultGrid: View {
    @Environment(\.theme) private var theme
    let result: QueryResult

    private var widths: [CGFloat] { result.columnWidths }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(Array(result.rows.enumerated()), id: \.offset) { index, row in
                        rowView(row, isAlternate: index.isMultiple(of: 2))
                    }
                    if result.isTruncated { truncationNotice }
                } header: {
                    headerRow
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(result.columns.enumerated()), id: \.offset) { index, name in
                Text(name)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(width: widths[index], height: 22, alignment: .leading)
            }
        }
        .background(theme.panelAlt)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func rowView(_ row: [String?], isAlternate: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.offset) { index, value in
                cell(value)
                    .padding(.horizontal, 9)
                    .frame(
                        width: index < widths.count ? widths[index] : 120,
                        height: 20,
                        alignment: .leading)
            }
        }
        .background(isAlternate ? Color.clear : theme.panelAlt.opacity(0.5))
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
                .lineLimit(1)
                .textSelection(.enabled)
        } else {
            Text(QueryResult.nullPlaceholder)
                .font(.system(size: 10.5, design: .monospaced).italic())
                .foregroundStyle(theme.textTertiary)
        }
    }

    private var truncationNotice: some View {
        Text("Stopped after \(result.rows.count) rows — the limit is in Settings ▸ Running.")
            .font(.system(size: 10))
            .foregroundStyle(theme.textTertiary)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
    }
}
