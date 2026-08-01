import SwiftUI
import LoblollyEngine

// MARK: - Node detail

struct NodeTab: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(InspectorPreferences.self) private var preferences
    /// Popover visibility only. Deliberately not persisted: opened from the
    /// "?", the explanation is a momentary lookup, not a mode to leave switched
    /// on. The inline presentation is the one that remembers, and it remembers
    /// through `InspectorPreferences` like every other section.
    @State private var isShowingHelp = false

    var body: some View {
        if let node = model.selectedNode, let document = model.document {
            VStack(alignment: .leading, spacing: 13) {
                header(node, document)

                // Open by default: choosing the inline setting is asking to see
                // the explanation, not to be given a second thing to click. It
                // still folds away like any other section.
                if preferences.helpPresentation == .inline {
                    InspectorSection(title: "What this node does") {
                        about(node)
                    }
                }

                metrics(node, document)

                if !node.conditions.isEmpty {
                    InspectorSection(title: "Conditions") {
                        ForEach(node.conditions, id: \.label) { condition in
                            labelledCode(condition.label, condition.value)
                        }
                    }
                }

                if let findings = model.findingsByNode[node.id], !findings.isEmpty {
                    InspectorSection(
                        title: "Findings on this node",
                        badge: "\(findings.count)"
                    ) {
                        ForEach(findings) { FindingRow(finding: $0) }
                    }
                }

                if !node.outputColumns.isEmpty {
                    InspectorSection(title: "Output columns") {
                        Text(node.outputColumns.joined(separator: ", "))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                rawFields(node)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "hand.tap")
                    .font(.system(size: 24))
                    .foregroundStyle(theme.textTertiary)
                Text("Select a node")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("Click a node in the graph, or a table name in the query.")
                    .font(.system(size: 11.5))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
        }
    }

    private func header(_ node: PlanNode, _ document: ExplainDocument) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: Theme.symbol(for: node.kind))
                    .foregroundStyle(theme.heat(document.impact(of: node)))
                Text(node.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)

                Spacer(minLength: 4)

                // Opt-in explanation. A popover rather than an inline
                // disclosure so opening it never shifts the metrics below --
                // which is the trade the inline setting takes the other way.
                if preferences.showsHelpIcon {
                    Button {
                        isShowingHelp.toggle()
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(isShowingHelp ? theme.accent : theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("What is a \(NodeGuide.explain(node).title)?")
                    .popover(isPresented: $isShowingHelp, arrowEdge: .trailing) {
                        about(node)
                            .padding(14)
                            .frame(width: 300)
                    }
                }
            }
            if let subject = node.subject {
                Text(subject)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
            }
            if let relationship = node.parentRelationship {
                Text("\(relationship) child of its parent")
                    .font(.system(size: 10))
                    .foregroundStyle(theme.textTertiary)
            }
        }
    }

    /// Metrics grouped by phase of query processing, each row carrying a
    /// node-aware explanation as its tooltip. All the wording lives in
    /// `MetricGuide` so the card and the stat tiles say the same thing.
    /// Plain-language description of the node type.
    ///
    /// Never shown unasked-for. Most people reading a plan already know what a
    /// Hash Join is; the ones who do not need it badly. Which is why it is
    /// either one click away behind the "?" or a section folded shut like any
    /// other, depending on the setting -- and never a paragraph occupying the
    /// top of the pane for everyone.
    private func about(_ node: PlanNode) -> some View {
        let explanation = NodeGuide.explain(node)

        return VStack(alignment: .leading, spacing: 8) {
            Text(explanation.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text(explanation.whatItIs)
                .foregroundStyle(theme.textPrimary)
            beat("Why this was chosen", explanation.whyChosen)
            beat("Watch for", explanation.whatToWatch)
        }
        .font(.system(size: 11.5))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func beat(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title.uppercased())
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(theme.textTertiary)
            Text(body)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metrics(_ node: PlanNode, _ document: ExplainDocument) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(MetricGuide.groupedMetrics(for: node, in: document), id: \.group) {
                group, items in
                InspectorSection(title: group.rawValue) {
                    VStack(spacing: 2) {
                        ForEach(items) { metric in
                            metricRow(metric)
                        }
                    }
                }
            }
        }
    }

    private func metricRow(_ metric: MetricPresentation) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(metric.label)
                .foregroundStyle(metric.isStructural ? theme.textTertiary : theme.textSecondary)
            Spacer(minLength: 8)
            Text(metric.value)
                .foregroundStyle(valueColor(metric))
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: 11, design: .monospaced))
        .contentShape(Rectangle())
        .help(metric.tooltip)
    }

    private func valueColor(_ metric: MetricPresentation) -> Color {
        if let severity = metric.severity { return theme.color(for: severity) }
        // Structural metrics are real numbers that carry no signal for this
        // node type, so they recede rather than disappear.
        return metric.isStructural ? theme.textTertiary : theme.textPrimary
    }


    private func rawFields(_ node: PlanNode) -> some View {
        // Anything the app does not model explicitly is still visible here, so
        // the inspector never hides what Postgres reported. Which fields those
        // are, and in what order, is decided by MetricGuide.
        let extras = MetricGuide.unmodelledFields(of: node)

        // The count belongs in the badge rather than the title: a title that
        // changes with the node would be a different section every time, and
        // the collapse state is keyed by it.
        return InspectorSection(
            title: "All reported fields",
            badge: "\(extras.count)",
            startsCollapsed: true
        ) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(extras, id: \.key) { key, value in
                    HStack(alignment: .top) {
                        Text(key).foregroundStyle(theme.textSecondary)
                        Spacer(minLength: 8)
                        Text(value.displayString)
                            .foregroundStyle(theme.textPrimary)
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.system(size: 10, design: .monospaced))
                }
            }
        }
    }

    private func labelledCode(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background(theme.panelAlt, in: RoundedRectangle(cornerRadius: 6))
    }
}
