import Foundation

/// A group of nodes that run together, passing rows straight through, up to a
/// node that has to finish before the next group can start.
///
/// A plan reads as a tree but does not run as one. A hash table is complete
/// before the first probe, and a sort has read everything before it returns
/// anything. Cutting the tree at those nodes gives the steps the query went
/// through, which is what "where is it now?" and "what was it waiting for?" are
/// asking about.
public struct PlanStage: Identifiable, Sendable, Hashable {

    /// What ends the stage.
    public enum Ending: Sendable, Hashable {
        case hashTable, sort, hashGroups, aggregate, setOperation, bitmap
        /// A subquery whose value is computed the first time it is needed.
        case initPlan
        /// A CTE. The exception to "finishes before the next one starts": it is
        /// filled as it is read, so it overlaps the stage reading it.
        case cte
        /// The top of the plan.
        case result, write
    }

    /// Position in the order the stages finish, from 1.
    public let number: Int
    public let ending: Ending
    /// The node that ends the stage.
    public let headID: Int
    /// Every node in the stage, in plan order.
    public let nodeIDs: [Int]
    public let title: String
    public let explanation: String
    /// Milliseconds of work by the stage's own nodes. Like every share here it
    /// sums parallel workers, so it is not time on the clock.
    public let work: Double?
    /// Share of the plan's work, or of its estimated cost without ANALYZE.
    /// Every node is in exactly one stage, so these total 1.
    public let share: Double
    /// Rows the stage handed on. Nil without ANALYZE, and for a bitmap, whose
    /// contents Postgres does not count reliably.
    public let rows: Double?
    /// How many times the stage ran, when it was more than once. A stage inside
    /// a nested loop's inner side is not one step but many.
    public let repeats: Double?
    public let wasExecuted: Bool
    /// The stage that uses this one's output. Nil for the last.
    public let feeds: Int?

    public var id: Int { number }
}

extension ExplainDocument {

    /// The plan's stages, in the order they finish.
    public var stages: [PlanStage] {
        var builder = StageBuilder()
        builder.open(root)
        return builder.finished.enumerated().map { index, draft in
            stage(draft, number: index + 1, order: builder.finished.map(\.head.id))
        }
    }

    /// The stage a node belongs to.
    public static func stage(containing nodeID: Int, in stages: [PlanStage]) -> PlanStage? {
        stages.first { $0.nodeIDs.contains(nodeID) }
    }

    private func stage(_ draft: StageBuilder.Draft, number: Int, order: [Int]) -> PlanStage {
        let head = draft.head
        let nodes = draft.nodes.sorted { $0.id < $1.id }
        let times = nodes.compactMap(\.metrics.exclusiveTime)
        let loops = head.metrics.actualLoops
        let isBitmap = draft.ending == .bitmap
        return PlanStage(
            number: number,
            ending: draft.ending,
            headID: head.id,
            nodeIDs: nodes.map(\.id),
            title: draft.title,
            explanation: draft.ending.explanation,
            work: times.isEmpty ? nil : times.reduce(0, +),
            share: nodes.reduce(0) { $0 + impact(of: $1) },
            rows: isBitmap ? nil : head.metrics.totalActualRows,
            repeats: hasActuals && loops > 1 && !loopsCountProcesses(head) ? loops : nil,
            wasExecuted: head.metrics.wasExecuted,
            feeds: draft.parentHead
                .flatMap { order.firstIndex(of: $0) }
                .map { $0 + 1 })
    }
}

/// Walks the tree in the order the executor does, closing a stage whenever its
/// last node is done.
private struct StageBuilder {
    struct Draft {
        let head: PlanNode
        let ending: PlanStage.Ending
        let parentHead: Int?
        var nodes: [PlanNode] = []
    }

    private(set) var finished: [Draft] = []

    mutating func open(_ root: PlanNode) {
        close(Draft(
            head: root,
            ending: root.kind == .modifyTable ? .write : .result,
            parentHead: nil))
    }

    private mutating func close(_ draft: Draft) {
        var draft = draft
        visit(draft.head, into: &draft)
        finished.append(draft)
    }

    private mutating func visit(_ node: PlanNode, into draft: inout Draft) {
        draft.nodes.append(node)
        for child in Self.executionOrder(of: node) {
            if let ending = Self.ending(of: child, under: node) {
                close(Draft(head: child, ending: ending, parentHead: draft.head.id))
            } else {
                visit(child, into: &draft)
            }
        }
    }

    /// Subqueries that are computed once come first, then a hash join's inner
    /// side, which is built before the outer side is read. Everything else runs
    /// in the order it is printed.
    private static func executionOrder(of node: PlanNode) -> [PlanNode] {
        let initPlans = node.children.filter { $0.parentRelationship == "InitPlan" }
        var rest = node.children.filter { $0.parentRelationship != "InitPlan" }
        if node.kind == .hashJoin, let build = rest.firstIndex(where: { $0.kind == .hash }) {
            rest.insert(rest.remove(at: build), at: 0)
        }
        return initPlans + rest
    }

    private static func ending(of node: PlanNode, under parent: PlanNode) -> PlanStage.Ending? {
        if node.parentRelationship == "InitPlan" {
            return node.subplanName?.hasPrefix("CTE ") == true ? .cte : .initPlan
        }
        // Whatever sits under a bitmap heap scan builds the bitmap, and the scan
        // starts once it is whole. Not `isBlocking`, which is about how far a
        // LIMIT reaches and has nothing to say about a node with no input.
        if parent.kind == .bitmapHeapScan { return .bitmap }
        return node.kind.isBlocking ? PlanStage.Ending(blocking: node.kind) : nil
    }
}

extension StageBuilder.Draft {
    /// What the stage does. Names the table when it only reads one, and says so
    /// when it joins, since that is usually most of the work.
    var title: String {
        let scans = Set(nodes.filter(\.kind.isScan).compactMap(\.qualifiedRelation))
        let joins = nodes.contains { $0.kind.isJoin }
        let source = !joins && scans.count == 1 ? " of \(scans.first ?? "")" : ""

        func phrase(_ action: String) -> String {
            joins ? "Join and " + action.lowercased() : action + source
        }
        switch ending {
        case .hashTable:    return phrase("Build a hash table")
        case .sort:         return phrase("Sort the rows")
        case .hashGroups:   return phrase("Group the rows")
        case .aggregate:    return phrase("Aggregate the rows")
        case .setOperation: return "Compare two sets of rows"
        case .bitmap:       return "Build a bitmap" + (head.subject.map { " from \($0)" } ?? "")
        case .initPlan:     return "Compute \(head.subplanName ?? "a subquery")"
        case .cte:          return "Fill \(head.subplanName ?? "a CTE")"
        case .write:        return joins ? "Join and write the rows" : "Write the rows"
        case .result:
            // The top node can itself be one that holds everything back.
            let action: String
            switch PlanStage.Ending(blocking: head.kind) {
            case .sort:       action = "sort and return the rows"
            case .hashGroups: action = "group and return the rows"
            case .aggregate:  action = "aggregate and return the result"
            default:          action = "return the rows"
            }
            return joins
                ? (action == "return the rows" ? "Join and return the rows" : "Join, " + action)
                : action.prefix(1).uppercased() + action.dropFirst()
        }
    }
}

extension PlanStage.Ending {
    init?(blocking kind: NodeKind) {
        switch kind {
        case .hash:          self = .hashTable
        case .sort:          self = .sort
        case .hashAggregate: self = .hashGroups
        case .aggregate:     self = .aggregate
        case .setOp:         self = .setOperation
        default:             return nil
        }
    }

    var explanation: String {
        switch self {
        case .hashTable:
            return "The table has to be complete before the join can look anything up in it."
        case .sort:
            return "The first row out could be the last one read, so all of them are read first."
        case .hashGroups:
            return "Any group could gain another row until the input ends, so none is returned before then."
        case .aggregate:
            return "The answer is one row, known only when the input ends."
        case .setOperation:
            return "Rows are counted on both sides before any can be returned."
        case .bitmap:
            return "The index is read in full to find which pages matter, then the table is read in page order."
        case .initPlan:
            return "Computed once, the first time its value is needed, and reused."
        case .cte:
            return "Filled as it is read, so it overlaps the stage that reads it."
        case .result:
            return "Rows go to the client as this stage produces them."
        case .write:
            return "Each row is written as this stage produces it."
        }
    }
}
