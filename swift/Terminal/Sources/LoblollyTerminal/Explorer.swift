import Foundation
import LoblollyEngine
import Tint

/// What the explorer is showing, and what each key does to it.
///
/// Holds no drawing, so all of it can be tested by pressing keys.
struct Explorer {
    enum View: Int, CaseIterable {
        case nodes, stages, pipeline, findings

        var title: String {
            switch self {
            case .nodes: return "Nodes"
            case .stages: return "Stages"
            case .pipeline: return "Pipeline"
            case .findings: return "Findings"
            }
        }
    }

    enum Outcome: Equatable { case carryOn, quit }

    let plan: LoadedPlan
    private(set) var view = View.nodes
    private(set) var order = PlanBreakdown.Order.planOrder
    private(set) var rows: [BreakdownRow]
    private(set) var isHelpShown = false
    /// Lines the detail pane is scrolled by. The screen stops at the end of the
    /// text, which depends on its width.
    private(set) var detailScroll = 0

    private(set) var selectedNodeID: Int
    private(set) var selectedStage = 0
    private(set) var selectedStep = 0
    private(set) var selectedFinding = 0

    init(plan: LoadedPlan) {
        self.plan = plan
        rows = PlanBreakdown.rows(for: plan.document, order: .planOrder)
        selectedNodeID = plan.document.root.id
        selectedStep = plan.pipeline.entries.indices
            .max { plan.pipeline.entries[$0].share < plan.pipeline.entries[$1].share } ?? 0
    }

    var selectedNode: PlanNode {
        plan.document.root.node(withID: selectedNodeID) ?? plan.document.root
    }

    var selectedRow: Int { rows.firstIndex { $0.nodeID == selectedNodeID } ?? 0 }

    var stage: PlanStage { plan.stages[selectedStage] }

    var finding: Diagnostic? {
        plan.findings.indices.contains(selectedFinding) ? plan.findings[selectedFinding] : nil
    }

    // MARK: - Keys

    mutating func handle(_ key: Key) -> Outcome {
        if key == .ctrlC || key == .char("q") { return .quit }
        if isHelpShown {
            isHelpShown = false
            return .carryOn
        }

        switch key {
        case .char("?"): isHelpShown = true
        case .tab, .right, .char("l"): show(offset: 1)
        case .left, .char("h"): show(offset: -1)
        case .char("1"): show(.nodes)
        case .char("2"): show(.stages)
        case .char("3"): show(.pipeline)
        case .char("4"): show(.findings)
        case .down, .char("j"): move(by: 1)
        case .up, .char("k"): move(by: -1)
        case .home, .char("g"): move(by: -.max / 2)
        case .end, .char("G"): move(by: .max / 2)
        case .pageDown, .char(" "), .scrollDown:
            detailScroll += key == .scrollDown ? 3 : 10
        case .pageUp, .char("b"), .scrollUp:
            detailScroll = max(0, detailScroll - (key == .scrollUp ? 3 : 10))
        case .char("s"): toggleOrder()
        case .enter: openNode()
        default: break
        }
        return .carryOn
    }

    /// Keeps the scroll within what there was to scroll, once that is known.
    func clampedScroll(lines: Int, height: Int) -> Int {
        min(detailScroll, max(0, lines - height))
    }

    private mutating func show(offset: Int) {
        let count = View.allCases.count
        show(View(rawValue: (view.rawValue + offset + count) % count) ?? .nodes)
    }

    private mutating func show(_ next: View) {
        guard next != view else { return }
        // Keep the place: the stage opened is the one the node belongs to.
        if next == .stages, view == .nodes,
           let index = plan.stages.firstIndex(where: { $0.nodeIDs.contains(selectedNodeID) }) {
            selectedStage = index
        }
        view = next
        detailScroll = 0
    }

    private mutating func move(by offset: Int) {
        func moved(_ index: Int, count: Int) -> Int {
            min(max(0, count - 1), max(0, index + offset))
        }
        switch view {
        case .nodes: selectedNodeID = rows[moved(selectedRow, count: rows.count)].nodeID
        case .stages: selectedStage = moved(selectedStage, count: plan.stages.count)
        case .pipeline: selectedStep = moved(selectedStep, count: plan.pipeline.entries.count)
        case .findings: selectedFinding = moved(selectedFinding, count: plan.findings.count)
        }
        detailScroll = 0
    }

    private mutating func toggleOrder() {
        guard view == .nodes else { return }
        order = order == .planOrder ? .slowestFirst : .planOrder
        rows = PlanBreakdown.rows(for: plan.document, order: order)
    }

    /// Goes to the node behind the selected stage or finding.
    private mutating func openNode() {
        switch view {
        case .nodes: return
        case .stages: selectedNodeID = stage.headID
        case .pipeline:
            guard plan.pipeline.entries[selectedStep].step == .execute else { return }
        case .findings:
            guard let nodeID = finding?.nodeID else { return }
            selectedNodeID = nodeID
        }
        show(.nodes)
    }
}
