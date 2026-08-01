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
    @Environment(PanelLayout.self) private var layout

    enum Tab: String, CaseIterable, Identifiable {
        case results = "Results"
        case plan = "Plan JSON"
        case terminal = "Terminal"
        var id: String { rawValue }
    }

    @AppStorage("dev.loblolly.resultsTab") private var tabRaw = Tab.results.rawValue
    /// The outline is the point of the tab; raw text is there for select-all,
    /// search and pasting somewhere else.
    @AppStorage("dev.loblolly.planAsText") private var showsPlanAsText = false

    private var tab: Tab { Tab(rawValue: tabRaw) ?? .results }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(panel: .output, title: "OUTPUT — \(tab.rawValue.uppercased())") {
                tabs
                Spacer(minLength: 8)
                status
            }
            if !layout.isCollapsed(.output) {
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.panel)
    }

    private var tabs: some View {
        Picker("", selection: Binding(get: { tab }, set: { tabRaw = $0.rawValue })) {
            ForEach(Tab.allCases) { option in
                Text(option.rawValue).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.mini)
        .fixedSize()
    }

    @ViewBuilder
    private var status: some View {
        switch tab {
        case .results:
            if let result = model.queryResult, !result.isEmpty {
                Text(Fmt.duration(result.duration))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
            }
        case .terminal:
            EmptyView()
        case .plan:
            if model.planJSON != nil {
                HStack(spacing: 8) {
                    Picker("", selection: $showsPlanAsText) {
                        Text("Tree").tag(false)
                        Text("Text").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .fixedSize()

                    Button("Copy") { copyPlan() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(theme.accent)
                }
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
                ResultTable(result: result)
            } else {
                placeholder(model.resultAbsence.message)
            }
        case .plan:
            planContent
        case .terminal:
            ConsolePane()
        }
    }

    @ViewBuilder
    private var planContent: some View {
        if let outline = model.planOutline, !showsPlanAsText {
            JSONOutlineView(root: outline)
        } else if let json = model.planJSONForDisplay {
            ScrollView([.horizontal, .vertical]) {
                Text(json)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            placeholder("Run a query to see what the server returned.")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
