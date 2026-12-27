import Foundation

/// One node, flattened into a row for the breakdown list.
public struct BreakdownRow: Identifiable, Sendable, Hashable {
    /// Ties the row back to the canvas and the inspector.
    public let nodeID: Int
    /// Depth in the plan tree, used for indentation in plan order.
    public let depth: Int
    /// `PlanNode.title`, so the breakdown, the card and the inspector never
    /// name the same node differently.
    public let title: String
    public let subject: String?
    public let kind: NodeKind
    /// Share of the plan's work, 0...1. Shares across all rows total 1.
    public let share: Double
    /// Time this node spent on its own work. `nil` without ANALYZE.
    public let selfTime: Double?

    public var id: Int { nodeID }

    /// The subject without its schema, for when there is no room for both.
    public var shortSubject: String? {
        subject.map { String($0[($0.lastIndex(of: ".").map($0.index(after:)) ?? $0.startIndex)...]) }
    }

    /// Rows this small are visual noise -- in the recursive fixture half the
    /// plan falls below this -- so the view dims them rather than removing
    /// them, which would break the tree.
    public var isTrivial: Bool { share < 0.01 }
}

/// Flattens a plan into rows ranked by how much work each node did.
///
/// Pure and UI-free so it can be tested without a host app, matching
/// `MetricGuide` and `NodeGuide`. All the share arithmetic already exists on
/// `ExplainDocument` -- this only decides ordering and shape.
public enum PlanBreakdown {

    public enum Order: String, Sendable, CaseIterable, Identifiable {
        /// Tree order, top-down, indented by depth. Shows structure.
        case planOrder
        /// Biggest share first. Answers "what is slow" directly.
        case slowestFirst

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .planOrder:    return "Plan order"
            case .slowestFirst: return "Slowest first"
            }
        }
    }

    public static func rows(for document: ExplainDocument, order: Order) -> [BreakdownRow] {
        // `impact` is share of measured work, or share of estimated cost when
        // the plan was not run with ANALYZE -- so this needs no branching for
        // the estimates-only case.
        let rows = document.allNodes.map { node in
            BreakdownRow(
                nodeID: node.id,
                depth: node.depth,
                title: node.title,
                subject: node.subject,
                kind: node.kind,
                share: document.impact(of: node),
                selfTime: node.metrics.exclusiveTime)
        }

        switch order {
        case .planOrder:
            // `allNodes` is already depth-first pre-order, which is the order
            // the plan prints in.
            return rows
        case .slowestFirst:
            return rows.sorted {
                if $0.share != $1.share { return $0.share > $1.share }
                // Stable tie-break, so equal shares do not shuffle between
                // renders.
                return $0.nodeID < $1.nodeID
            }
        }
    }

    /// The largest share in the plan.
    ///
    /// Bars are scaled against this rather than against 100%: the heaviest node
    /// is usually around a third of the plan, so true-scale bars would all be
    /// stubs and impossible to compare. The printed percentage carries the
    /// honest figure.
    public static func maxShare(_ rows: [BreakdownRow]) -> Double {
        rows.map(\.share).max() ?? 0
    }

    /// Bar width as a fraction of the available track, 0...1.
    public static func barFraction(_ row: BreakdownRow, maxShare: Double) -> Double {
        guard maxShare > 0 else { return 0 }
        return min(1, max(0, row.share / maxShare))
    }
}
