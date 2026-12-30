import Foundation
import LoblollyEngine
import Testing
import Tint
@testable import LoblollyTerminal

func plan(_ name: String, query: String? = nil) throws -> LoadedPlan {
    // swift/Terminal/Tests/LoblollyTerminalTests/ -> the repo root
    let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
        url.deletingLastPathComponent()
    }
    let json = try String(
        contentsOf: root.appendingPathComponent("fixtures/plans/\(name).json"), encoding: .utf8)
    return LoadedPlan(document: try ExplainParser.parse(json: json, query: query))
}

private let query = """
    SELECT p.name, sum(oi.quantity) AS units FROM shop.order_items oi
    JOIN shop.products p ON p.product_id = oi.product_id
    JOIN shop.orders o ON o.order_id = oi.order_id
    GROUP BY p.name
    """

private func screen(_ explorer: Explorer, width: Int = 140, height: Int = 45) -> String {
    let area = Rect(x: 0, y: 0, width: width, height: height)
    var buffer = Buffer(area: area)
    ExplorerScreen(theme: ExplorerTheme(.builtInDark))
        .render(explorer, area: area, buffer: &buffer)
    return buffer.allText().joined(separator: "\n")
}

private func press(_ keys: Key..., on explorer: inout Explorer) {
    for key in keys { _ = explorer.handle(key) }
}

@Suite struct ExplorerTests {
    @Test func movingStopsAtTheEnds() throws {
        var explorer = Explorer(plan: try plan("sample-plan-limit"))
        press(.up, on: &explorer)
        #expect(explorer.selectedRow == 0)
        press(.down, .char("j"), on: &explorer)
        #expect(explorer.selectedRow == 2)
        press(.end, .down, on: &explorer)
        #expect(explorer.selectedRow == explorer.rows.count - 1)
        press(.home, on: &explorer)
        #expect(explorer.selectedRow == 0)
    }

    @Test func changingViewKeepsThePlace() throws {
        var explorer = Explorer(plan: try plan("sample-plan-limit"))
        press(.end, on: &explorer)
        let node = explorer.selectedNodeID
        press(.char("2"), on: &explorer)
        #expect(explorer.view == .stages)
        #expect(explorer.stage.nodeIDs.contains(node))
        press(.enter, on: &explorer)
        #expect(explorer.view == .nodes)
        #expect(explorer.selectedNodeID == explorer.stage.headID)
        press(.left, on: &explorer)
        #expect(explorer.view == .findings)
        press(.tab, on: &explorer)
        #expect(explorer.view == .nodes)
    }

    @Test func sortingKeepsTheSelection() throws {
        var explorer = Explorer(plan: try plan("sample-plan-limit"))
        press(.down, .down, .down, on: &explorer)
        let node = explorer.selectedNodeID
        press(.char("s"), on: &explorer)
        #expect(explorer.order == .slowestFirst)
        #expect(explorer.selectedNodeID == node)
        #expect(explorer.rows.first?.title == "Parallel Hash Join")
    }

    @Test func quittingAndHelp() throws {
        var explorer = Explorer(plan: try plan("sample-plan-limit"))
        press(.char("?"), on: &explorer)
        #expect(screen(explorer).contains("Any key closes this"))
        press(.down, on: &explorer)
        #expect(!explorer.isHelpShown)
        #expect(explorer.selectedRow == 0)
        #expect(explorer.handle(.char("q")) == .quit)
        #expect(explorer.handle(.ctrlC) == .quit)
    }

    @Test func eachViewShowsItsSubject() throws {
        var explorer = Explorer(plan: try plan("sample-plan-limit", query: query))
        let nodes = screen(explorer)
        #expect(nodes.contains("Parallel Hash Join"))
        #expect(nodes.contains("╭─ Query"))
        #expect(nodes.contains("What the planner predicted"))
        press(.char("2"), on: &explorer)
        #expect(screen(explorer).contains("Build a hash table of shop.products"))
        press(.char("3"), on: &explorer)
        #expect(screen(explorer).contains("Rewrite"))
        press(.char("4"), on: &explorer)
        #expect(screen(explorer).contains("34% of the plan's work"))
    }

    /// Every fixture, in every view, at sizes down to nothing: a crash here is a
    /// crash in somebody's terminal, with the cursor hidden.
    @Test func drawsAnythingAtAnySize() throws {
        for name in ["sample-plan-limit", "sample-plan-estimates-only", "sample-plan-recursive",
                     "rule-partition-discard"] {
            for (width, height) in [(200, 60), (100, 30), (80, 24), (30, 10), (12, 6), (3, 3), (1, 1)] {
                var explorer = Explorer(plan: try plan(name, query: query))
                for _ in Explorer.View.allCases {
                    press(.end, .pageDown, on: &explorer)
                    _ = screen(explorer, width: width, height: height)
                    press(.char("?"), on: &explorer)
                    _ = screen(explorer, width: width, height: height)
                    press(.escape, .tab, on: &explorer)
                }
            }
        }
    }

    @Test func scrollingStopsAtTheEndOfTheText() throws {
        var explorer = Explorer(plan: try plan("sample-plan-limit"))
        for _ in 0..<50 { press(.pageDown, on: &explorer) }
        #expect(explorer.clampedScroll(lines: 60, height: 40) == 20)
        #expect(explorer.clampedScroll(lines: 10, height: 40) == 0)
        #expect(screen(explorer).contains("What to watch"))
    }

    @Test func escapeSequencesInAQueryAreNotSentToTheTerminal() throws {
        let explorer = Explorer(plan: try plan(
            "sample-plan-limit", query: "SELECT '\u{1b}]0;owned\u{7}' FROM shop.orders"))
        #expect(!screen(explorer).unicodeScalars.contains { $0.value == 0x1b || $0.value == 7 })
    }
}

@Suite struct TextReportTests {
    private func report(_ name: String, _ sections: [Invocation.Section], color: Bool = false) throws -> String {
        TextReport(plan: try plan(name), style: TextStyle(width: 100, color: color)).text(sections: sections)
    }

    @Test func planTree() throws {
        let lines = try report("sample-plan-limit", [.plan]).split(separator: "\n")
        #expect(lines.count == 2 + 12)
        #expect(lines[1] == " work      time    rows  node")
        #expect(lines.contains { $0.hasPrefix("  34%    119 ms    706k") && $0.hasSuffix("├─ Parallel Hash Join") })
    }

    @Test func estimatesAreNotPresentedAsMeasurements() throws {
        let text = try report("sample-plan-estimates-only", [.plan, .pipeline])
        #expect(text.contains(" cost    rows  node"))
        #expect(!text.contains(" ms "))
        #expect(text.contains("execute not run"))
    }

    @Test func colorIsOnlyThereWhenAskedFor() throws {
        #expect(!(try report("sample-plan-recursive", Invocation.Section.allCases)).contains("\u{1b}"))
        #expect(try report("sample-plan-recursive", [.summary], color: true).contains("\u{1b}[1m"))
    }

    @Test func treeLines() {
        #expect(PlainText.treePrefixes(depths: [0, 1, 2, 2, 1, 2]) == [
            "", "├─ ", "│  ├─ ", "│  └─ ", "└─ ", "   └─ ",
        ])
    }

    @Test func wrapping() {
        #expect(PlainText.wrap("one two three", width: 7) == ["one two", "three"])
        #expect(PlainText.wrap("abcdefgh ij", width: 3) == ["abc", "def", "gh", "ij"])
    }
}
