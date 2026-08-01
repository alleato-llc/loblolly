import SwiftUI
import LoblollyEngine

/// The right-hand pane: the plan explained in words, the findings list, and
/// the details of whichever node is selected.
struct InspectorPane: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(PanelLayout.self) private var layout

    enum Tab: String, CaseIterable, Identifiable {
        case summary = "Summary"
        case findings = "Findings"
        case node = "Node"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .summary

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(panel: .inspector) { picker }
            if layout.isCollapsed(.inspector) {
                EmptyView()
            } else if model.document == nil {
                Divider()
                placeholder
            } else {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch tab {
                        case .summary:  SummaryTab()
                        case .findings: FindingsTab()
                        case .node:     NodeTab()
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(theme.panel)
        // Clicking a node in the canvas should show that node, not leave the
        // user staring at the tab they happened to be on.
        .onChange(of: model.selectedNodeID) { _, newValue in
            if newValue != nil { tab = .node }
        }
    }

    private var picker: some View {
        Picker("", selection: $tab) {
            ForEach(Tab.allCases) { item in
                if item == .findings, !model.findings.isEmpty {
                    Text("\(item.rawValue) (\(model.findings.count))").tag(item)
                } else {
                    Text(item.rawValue).tag(item)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
    }

    private var placeholder: some View {
        VStack {
            Spacer()
            Text("Run a query to see its analysis.")
                .font(.system(size: 12))
                .foregroundStyle(theme.textTertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
