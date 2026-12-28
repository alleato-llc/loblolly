import LoblollyEngine
import Tint

/// Draws the explorer: a list on the left, the selected thing on the right.
struct ExplorerScreen {
    let theme: ExplorerTheme

    func render(_ explorer: Explorer, area: Rect, buffer: inout Buffer) {
        buffer.fill(area, cell: Cell(character: " ", style: theme.base))

        let parts = Layout(constraints: [.fixed(1), .fixed(1), .fill, .fixed(1)]).split(area)
        header(explorer).render(area: parts[0], buffer: &buffer)
        tabs(explorer).render(area: parts[1], buffer: &buffer)
        content(explorer, area: parts[2], buffer: &buffer)
        footer(explorer).render(area: parts[3], buffer: &buffer)

        if explorer.isHelpShown {
            Popup(width: 64, height: 15, clearStyle: theme.base) {
                block("Keys").containing(Text(lines: helpLines))
            }
            .render(area: area, buffer: &buffer)
        }
        removeControlCharacters(area, buffer: &buffer)
    }

    // MARK: - Around the edges

    private func header(_ explorer: Explorer) -> Text {
        let summary = explorer.plan.summary
        return Text(lines: [TextLine([
            StyledSpan(" \(summary.headline)  ", style: theme.strong),
            StyledSpan(summary.verdict, style: theme.severity(summary.verdictSeverity)),
        ])])
    }

    private func tabs(_ explorer: Explorer) -> Text {
        Text(lines: [TextLine([StyledSpan(" ", style: theme.base)]
            + Explorer.View.allCases.flatMap { view in
                [
                    StyledSpan(
                        " \(view.rawValue + 1) \(view.title) ",
                        style: view == explorer.view ? theme.currentTab : theme.secondary),
                    StyledSpan(" ", style: theme.base),
                ]
            })])
    }

    private func footer(_ explorer: Explorer) -> Text {
        var hints = "↑↓ select   tab view   space/b scroll"
        switch explorer.view {
        case .nodes:
            hints += explorer.order == .planOrder ? "   s slowest first" : "   s plan order"
        case .stages, .findings: hints += "   ⏎ open node"
        case .pipeline: break
        }
        return Text(" " + hints + "   ? keys   q quit", style: theme.faint)
    }

    private var helpLines: [TextLine] {
        [
            ("↑ ↓  k j", "select"), ("g G", "first, last"),
            ("tab ← →  1 2 3 4", "change view"),
            ("space b  PgDn PgUp", "scroll the detail, or use the wheel"),
            ("⏎", "open the node behind a stage or finding"),
            ("s", "nodes: slowest first, or plan order"),
            ("q  ctrl-c", "quit"),
        ].map { keys, meaning in
            TextLine([
                StyledSpan(" " + PlainText.left(keys, 20), style: theme.accent),
                StyledSpan(meaning, style: theme.base),
            ])
        } + [
            TextLine("", style: theme.base),
            TextLine(" Bars and percentages are shares of the plan's work,", style: theme.faint),
            TextLine(" which adds up parallel workers. It is not clock time.", style: theme.faint),
            TextLine("", style: theme.base),
            TextLine(" Any key closes this.", style: theme.faint),
        ]
    }

    // MARK: - The two panes

    private func content(_ explorer: Explorer, area: Rect, buffer: inout Buffer) {
        // Side by side when both fit, one above the other when they do not.
        let isWide = area.width >= 100
        let panes = Layout(
            direction: isWide ? .horizontal : .vertical,
            constraints: isWide ? [.percentage(56), .fill] : [.percentage(50), .fill]
        ).split(area)

        var listArea = panes[0]
        if explorer.view == .nodes, let query = explorer.plan.document.queryText,
           listArea.height >= 18 {
            let queryPane = QueryView(explorer: explorer, query: query, theme: theme)
            let wanted = queryPane.lineCount(width: listArea.width - 2) + 2
            let split = Layout(constraints: [
                .fill, .fixed(min(wanted, listArea.height * 2 / 5)),
            ]).split(listArea)
            listArea = split[0]
            block("Query").containing(queryPane).render(area: split[1], buffer: &buffer)
        }

        let lists = ExplorerLists(explorer: explorer, theme: theme, width: listArea.width - 2)
        block(lists.title).containing(lists.widget).render(area: listArea, buffer: &buffer)
        detail(explorer, area: panes[1], buffer: &buffer)
    }

    private func detail(_ explorer: Explorer, area: Rect, buffer: inout Buffer) {
        let height = max(0, area.height - 2)
        let writer = DetailText(explorer: explorer, theme: theme, width: max(10, area.width - 4))
        let lines = writer.lines
        let scroll = explorer.clampedScroll(lines: lines.count, height: height)
        let more = lines.count - height - scroll
        block(writer.title + (more > 0 ? "  ↓ \(more) more" : ""))
            .containing(Text(lines: lines.dropFirst(scroll).map {
                TextLine([StyledSpan(" ", style: theme.base)] + $0.spans)
            }))
            .render(area: area, buffer: &buffer)
    }

    private func block(_ title: String) -> Block {
        Block(
            title: title, titleStyle: theme.heading,
            borderStyle: .rounded, style: theme.border)
    }

    /// Once, on the finished screen, so that no pane can forget.
    private func removeControlCharacters(_ area: Rect, buffer: inout Buffer) {
        for y in area.y..<area.bottom {
            for x in area.x..<area.right where PlainText.isControl(buffer[x, y].character) {
                buffer[x, y].character = " "
            }
        }
    }
}
