import Foundation
import CoreGraphics

/// Geometry for one node on the canvas.
public struct LaidOutNode: Identifiable, Sendable, Hashable {
    public let id: Int
    public let frame: CGRect
    public let depth: Int
}

/// A parent-to-child connection, carrying the row volume that flowed along it.
public struct LaidOutEdge: Identifiable, Sendable, Hashable {
    public var id: String { "\(parentID)->\(childID)" }
    public let parentID: Int
    public let childID: Int
    /// Where the edge leaves the child (its top edge) and enters the parent.
    public let start: CGPoint
    public let end: CGPoint
    /// Rows the child emitted -- drives the edge's thickness.
    public let rows: Double?
    /// True for InitPlan/SubPlan attachments, which are drawn dashed because
    /// they are not part of the main data flow.
    public let isSubplan: Bool
}

/// The positioned plan, ready to draw.
public struct PlanLayout: Sendable {
    public var nodes: [LaidOutNode]
    public var edges: [LaidOutEdge]
    public var contentSize: CGSize
    /// Largest row count on any edge, used to normalise edge thickness.
    public var maxEdgeRows: Double

    public func frame(of id: Int) -> CGRect? {
        nodes.first { $0.id == id }?.frame
    }

    public static let empty = PlanLayout(
        nodes: [], edges: [], contentSize: .zero, maxEdgeRows: 0)
}

/// Lays a plan tree out top-down: root at the top, leaves at the bottom.
///
/// Data flows *up* the picture, from the scans at the bottom into the node that
/// produces the final result at the top, which matches how the plan is printed
/// and how people describe it ("the scan feeds the join").
///
/// The algorithm is the straightforward tidy-tree one: measure each subtree's
/// width bottom-up, then assign positions top-down, centring every parent over
/// the span its children occupy. It is not the most compact possible packing,
/// but it never overlaps and it keeps sibling subtrees visually separable,
/// which matters more here than saving horizontal space.
public enum PlanLayoutEngine {

    public struct Metrics: Sendable {
        public var nodeWidth: CGFloat = 214
        public var nodeHeight: CGFloat = 104
        /// Gap between adjacent sibling subtrees.
        public var siblingGap: CGFloat = 26
        /// Vertical gap between a parent's bottom and its children's top.
        public var levelGap: CGFloat = 62
        public var margin: CGFloat = 56

        /// A public struct still gets an *internal* memberwise initialiser, so
        /// this has to be spelled out for `Metrics()` to be usable as a default
        /// argument from outside the module.
        public init() {}
    }

    public static func layout(_ document: ExplainDocument, metrics: Metrics = Metrics()) -> PlanLayout {
        let root = document.root

        // Pass 1: how wide is each subtree?
        var subtreeWidth: [Int: CGFloat] = [:]
        measure(root, metrics: metrics, into: &subtreeWidth)

        // Pass 2: assign frames.
        var placed: [LaidOutNode] = []
        place(
            root,
            originX: metrics.margin,
            depth: 0,
            metrics: metrics,
            subtreeWidth: subtreeWidth,
            into: &placed)

        let frames = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0.frame) })

        // Pass 3: build edges between placed frames.
        var edges: [LaidOutEdge] = []
        var maxRows: Double = 0
        buildEdges(
            root,
            frames: frames,
            into: &edges,
            maxRows: &maxRows)

        let width = (subtreeWidth[root.id] ?? metrics.nodeWidth) + metrics.margin * 2
        let depth = CGFloat((placed.map(\.depth).max() ?? 0) + 1)
        let height = depth * metrics.nodeHeight
            + max(0, depth - 1) * metrics.levelGap
            + metrics.margin * 2

        return PlanLayout(
            nodes: placed,
            edges: edges,
            contentSize: CGSize(width: width, height: height),
            maxEdgeRows: maxRows)
    }

    // MARK: - Pass 1: measure

    @discardableResult
    private static func measure(
        _ node: PlanNode,
        metrics: Metrics,
        into widths: inout [Int: CGFloat]
    ) -> CGFloat {
        guard !node.children.isEmpty else {
            widths[node.id] = metrics.nodeWidth
            return metrics.nodeWidth
        }
        let childrenWidth = node.children.reduce(CGFloat(0)) { total, child in
            total + measure(child, metrics: metrics, into: &widths)
        }
        let gaps = metrics.siblingGap * CGFloat(node.children.count - 1)
        let width = max(metrics.nodeWidth, childrenWidth + gaps)
        widths[node.id] = width
        return width
    }

    // MARK: - Pass 2: place

    private static func place(
        _ node: PlanNode,
        originX: CGFloat,
        depth: Int,
        metrics: Metrics,
        subtreeWidth: [Int: CGFloat],
        into placed: inout [LaidOutNode]
    ) {
        let span = subtreeWidth[node.id] ?? metrics.nodeWidth
        let centerX = originX + span / 2
        let y = metrics.margin + CGFloat(depth) * (metrics.nodeHeight + metrics.levelGap)

        placed.append(LaidOutNode(
            id: node.id,
            frame: CGRect(
                x: centerX - metrics.nodeWidth / 2,
                y: y,
                width: metrics.nodeWidth,
                height: metrics.nodeHeight),
            depth: depth))

        var cursor = originX
        for child in node.children {
            let childSpan = subtreeWidth[child.id] ?? metrics.nodeWidth
            place(
                child,
                originX: cursor,
                depth: depth + 1,
                metrics: metrics,
                subtreeWidth: subtreeWidth,
                into: &placed)
            cursor += childSpan + metrics.siblingGap
        }
    }

    // MARK: - Pass 3: edges

    private static func buildEdges(
        _ node: PlanNode,
        frames: [Int: CGRect],
        into edges: inout [LaidOutEdge],
        maxRows: inout Double
    ) {
        guard let parentFrame = frames[node.id] else { return }
        for child in node.children {
            guard let childFrame = frames[child.id] else { continue }
            let rows = child.metrics.totalActualRows ?? child.metrics.planRows
            maxRows = max(maxRows, rows)

            let isSubplan = child.parentRelationship == "InitPlan"
                || child.parentRelationship == "SubPlan"

            edges.append(LaidOutEdge(
                parentID: node.id,
                childID: child.id,
                // Data flows upward: the edge starts at the child's top edge
                // and ends at the parent's bottom edge.
                start: CGPoint(x: childFrame.midX, y: childFrame.minY),
                end: CGPoint(x: parentFrame.midX, y: parentFrame.maxY),
                rows: rows,
                isSubplan: isSubplan))

            buildEdges(child, frames: frames, into: &edges, maxRows: &maxRows)
        }
    }
}
