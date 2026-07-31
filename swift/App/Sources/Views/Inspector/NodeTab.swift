import SwiftUI
import LoblollyEngine

// MARK: - Node detail

struct NodeTab: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    /// Deliberately not persisted: the explanation is a momentary lookup, not
    /// a mode to leave switched on.
    @State private var isShowingHelp = false

    var body: some View {
        if let node = model.selectedNode, let document = model.document {
            VStack(alignment: .leading, spacing: 13) {
                header(node, document)
                metrics(node, document)

                if !node.conditions.isEmpty {
                    section("Conditions") {
                        ForEach(node.conditions, id: \.label) { condition in
                            labelledCode(condition.label, condition.value)
                        }
                    }
                }

                if let findings = model.findingsByNode[node.id], !findings.isEmpty {
                    section("Findings on this node") {
                        ForEach(findings) { FindingRow(finding: $0) }
                    }
                }

                if !node.outputColumns.isEmpty {
                    section("Output columns") {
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
                // disclosure so opening it never shifts the metrics below.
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
    /// Shown only when the "?" beside the node title is clicked. Most people
    /// reading a plan already know what a Hash Join is; the ones who do not
    /// need it badly, so it is one click away rather than always occupying the
    /// top of the pane.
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
        .padding(14)
        .frame(width: 300)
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
                section(group.rawValue) {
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
        // the inspector never hides what Postgres reported. The exclusion set
        // is derived from MetricKind rather than restated here, so adding a
        // metric cannot leave a field showing twice or drop one entirely.
        let extras = node.raw
            .filter { !MetricGuide.keysShownElsewhere.contains($0.key) }
            .sorted { $0.key < $1.key }

        return DisclosureGroup("All reported fields (\(extras.count))") {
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
            .padding(.top, 4)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(theme.textSecondary)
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

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.textTertiary)
            content()
        }
    }
}
