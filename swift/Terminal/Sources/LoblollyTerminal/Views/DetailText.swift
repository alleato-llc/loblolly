import LoblollyEngine
import Tint

/// The right-hand pane: everything about the selected thing, as wrapped lines.
struct DetailText {
    let explorer: Explorer
    let theme: ExplorerTheme
    let width: Int

    private var plan: LoadedPlan { explorer.plan }

    var title: String {
        switch explorer.view {
        case .nodes: return "Node"
        case .stages: return "Stage \(explorer.stage.number) of \(plan.stages.count)"
        case .pipeline: return "Step"
        case .findings: return "Finding"
        }
    }

    var lines: [TextLine] {
        switch explorer.view {
        case .nodes: return node(explorer.selectedNode)
        case .stages: return stage(explorer.stage)
        case .pipeline: return step(plan.pipeline.entries[explorer.selectedStep])
        case .findings:
            return (explorer.finding.map { finding($0) + blank } ?? overview) + rulesNote
        }
    }

    /// Why the findings may not be the ones somebody else sees.
    private var rulesNote: [TextLine] {
        plan.document.rules.note.map { text($0, theme.faint) } ?? []
    }

    // MARK: - Node

    private func node(_ node: PlanNode) -> [TextLine] {
        let guide = NodeGuide.explain(node)
        var lines = text(node.title, theme.strong)
        if let subject = node.subject { lines += text(subject, theme.accent) }
        lines += blank + text(guide.whatItIs, theme.secondary)

        for finding in plan.findings(on: node.id) {
            lines += blank + self.finding(finding)
        }
        for section in MetricGuide.groupedMetrics(for: node, in: plan.document) {
            lines += heading(section.group.rawValue)
            lines += section.metrics.map { metric in
                pair(
                    metric.label, metric.value,
                    metric.severity.map(theme.severity)
                        ?? (metric.isStructural ? theme.faint : theme.base))
            }
        }
        let conditions = node.conditions
        if !conditions.isEmpty {
            lines += heading("Conditions")
            for condition in conditions {
                lines += text(condition.label, theme.faint) + text(condition.value, theme.base)
            }
        }
        if let stage = ExplainDocument.stage(containing: node.id, in: plan.stages) {
            lines += heading("Stage")
                + text("\(stage.number) of \(plan.stages.count): \(stage.title)", theme.base)
        }
        lines += heading("Why the planner chose it") + text(guide.whyChosen, theme.secondary)
        lines += heading("What to watch") + text(guide.whatToWatch, theme.secondary)
        return lines
    }

    // MARK: - Stage

    private func stage(_ stage: PlanStage) -> [TextLine] {
        var lines = text(stage.title, theme.strong)
            + text(StageText.figures(stage), theme.accent)
            + blank + text(stage.explanation, theme.secondary)
        if let repeats = stage.repeats {
            lines += blank + text(
                "This stage ran \(Fmt.rows(repeats)) times, each time the one that uses it "
                + "came back for more.", theme.secondary)
        }
        if let feeds = stage.feeds {
            lines += heading("Goes to")
                + text("Stage \(feeds): \(plan.stages[feeds - 1].title)", theme.base)
        }
        let sources = plan.stages.indices.compactMap { index in
            plan.stages[index].feeds == stage.number ? plan.stages[index] : nil
        }
        if !sources.isEmpty {
            lines += heading("Comes from")
            for source in sources {
                lines += text("Stage \(source.number): \(source.title)", theme.base)
            }
        }
        lines += heading("Nodes")
        for id in stage.nodeIDs {
            guard let node = plan.document.root.node(withID: id) else { continue }
            let name = [node.title, node.subject].compactMap { $0 }.joined(separator: " ")
            lines.append(pair(name, Fmt.share(plan.document.impact(of: node)), theme.base))
        }
        return lines
    }

    // MARK: - Step and finding

    private func step(_ entry: QueryPipeline.Entry) -> [TextLine] {
        text(entry.step.label, theme.strong)
            + text(StepText.time(entry, in: plan.document), theme.accent)
            + blank + text(entry.step.explanation, theme.secondary)
            + (plan.pipeline.note.map { blank + text($0, theme.faint) } ?? [])
    }

    private func finding(_ finding: Diagnostic) -> [TextLine] {
        text("● \(finding.severity.label): \(finding.title)", theme.severity(finding.severity))
            + text(finding.detail, theme.base)
            + (finding.recommendation.map { text($0, theme.good) } ?? [])
            + (finding.suggestedIndex.map { text($0, theme.accent) } ?? [])
    }

    private var overview: [TextLine] {
        plan.summary.paragraphs.flatMap { text($0, theme.secondary) + blank }
    }

    // MARK: - Lines

    private var blank: [TextLine] { [TextLine("", style: theme.base)] }

    private func text(_ text: String, _ style: Style) -> [TextLine] {
        PlainText.wrap(text, width: width).map { TextLine($0, style: style) }
    }

    private func heading(_ title: String) -> [TextLine] {
        blank + text(title, theme.heading)
    }

    private func pair(_ label: String, _ value: String, _ style: Style) -> TextLine {
        let room = max(0, width - value.count - 1)
        let label = PlainText.left(String(label.prefix(room)), room + 1)
        return TextLine([
            StyledSpan(label, style: theme.secondary), StyledSpan(value, style: style),
        ])
    }
}
