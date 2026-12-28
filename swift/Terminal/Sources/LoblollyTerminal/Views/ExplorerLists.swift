import LoblollyEngine
import Tint

/// The list for whichever view is open.
struct ExplorerLists {
    let explorer: Explorer
    let theme: ExplorerTheme
    let width: Int

    private var plan: LoadedPlan { explorer.plan }

    var title: String {
        switch explorer.view {
        case .nodes: return explorer.order == .planOrder ? "Plan" : "Plan, slowest first"
        case .stages: return "Stages, in the order they finish"
        case .pipeline: return "From text to rows"
        case .findings: return "Findings"
        }
    }

    var widget: ListWidget {
        switch explorer.view {
        case .nodes: return list(nodes, selected: explorer.selectedRow)
        case .stages: return list(stages, selected: explorer.selectedStage)
        case .pipeline: return list(steps, selected: explorer.selectedStep)
        case .findings:
            return plan.findings.isEmpty
                ? list([TextLine("Nothing to report.", style: theme.good)], selected: nil)
                : list(findings, selected: explorer.selectedFinding)
        }
    }

    private func list(_ lines: [TextLine], selected: Int?) -> ListWidget {
        ListWidget(
            items: lines.map { ListWidget.Item($0, style: theme.base) }, selected: selected,
            highlightStyle: theme.selection, highlightSymbol: "▌")
    }

    // MARK: - Rows

    private var nodes: [TextLine] {
        let rows = explorer.rows
        let prefixes = explorer.order == .planOrder
            ? PlainText.treePrefixes(depths: rows.map(\.depth))
            : rows.map { _ in "" }
        let heaviest = PlanBreakdown.maxShare(rows)
        return zip(rows, prefixes).map { row, prefix in
            var name = [
                StyledSpan(prefix, style: theme.border),
                StyledSpan(row.title, style: row.isTrivial ? theme.secondary : theme.strong),
            ]
            if let severity = plan.worstSeverity(on: row.nodeID) {
                name.append(StyledSpan(" ●", style: theme.severity(severity)))
            }
            if let subject = row.subject {
                name.append(StyledSpan(" " + subject, style: theme.accent))
            }
            return line(
                name, share: row.share,
                bar: PlanBreakdown.barFraction(row, maxShare: heaviest),
                time: row.selfTime)
        }
    }

    private var stages: [TextLine] {
        let heaviest = plan.stages.map(\.share).reduce(0, max)
        return plan.stages.map { stage in
            line(
                [
                    StyledSpan(PlainText.right("\(stage.number)", 2) + "  ", style: theme.faint),
                    StyledSpan(
                        stage.title, style: stage.wasExecuted ? theme.strong : theme.faint),
                ],
                share: stage.share,
                bar: heaviest > 0 ? stage.share / heaviest : 0,
                time: stage.work)
        }
    }

    private var steps: [TextLine] {
        let entries = plan.pipeline.entries
        let longest = entries.map(\.share).reduce(0, max)
        return entries.map { entry in
            line(
                [StyledSpan(
                    entry.step.label, style: entry.duration == nil ? theme.faint : theme.strong)],
                share: entry.duration == nil ? nil : entry.share,
                bar: longest > 0 ? entry.share / longest : 0,
                time: entry.duration)
        }
    }

    private var findings: [TextLine] {
        plan.findings.map { finding in
            TextLine([
                StyledSpan("● ", style: theme.severity(finding.severity)),
                StyledSpan(finding.title, style: theme.strong),
            ])
        }
    }

    /// A name, then a bar and figures in columns. The name gives way when there
    /// is not room for both; the figures never do.
    private func line(
        _ name: [StyledSpan], share: Double?, bar: Double, time: Double?
    ) -> TextLine {
        let barWidth = width >= 60 ? 10 : 0
        let figures = " " + PlainText.right(share.map(Fmt.share) ?? "", 5)
            + " " + PlainText.right(Fmt.duration(time), 8) + " "
        let room = max(0, width - 1 - barWidth - figures.count)

        var spans: [StyledSpan] = []
        var used = 0
        for span in name {
            // One short, so a long name never touches the bar.
            let text = String(span.text.prefix(max(0, room - 1 - used)))
            spans.append(StyledSpan(text, style: span.style))
            used += text.count
        }
        spans.append(StyledSpan(String(repeating: " ", count: room - used), style: theme.base))
        if barWidth > 0 {
            let filled = min(barWidth, Int((bar * Double(barWidth)).rounded()))
            spans.append(StyledSpan(
                String(repeating: "█", count: filled), style: theme.heat(share ?? 0)))
            spans.append(StyledSpan(
                String(repeating: "░", count: barWidth - filled), style: theme.border))
        }
        spans.append(StyledSpan(figures, style: theme.secondary))
        return TextLine(spans)
    }
}
