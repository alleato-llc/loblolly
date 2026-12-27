import Foundation

/// The single verdict on how concentrated a plan's work is in one node.
///
/// Shared by the finding, the summary tile and the inspector row for the same
/// reason `estimateSeverity` is: three copies of a threshold drift apart.
extension ExplainDocument {

    public static let hotspotShare = 0.25
    public static let severeHotspotShare = 0.50
    /// A node has to have taken real time before its share means anything.
    /// Without this, a trivial plan reports "100% of the plan's work" for
    /// 0.03 ms of index lookup.
    public static let hotspotMinTime = 1.0

    /// Whether a node is a hotspot, and how much of one.
    ///
    /// Never past moderate. Some node always does most of the work, including in
    /// a plan that could not be better, so this says where to look and not that
    /// something is wrong.
    public func hotspotSeverity(for node: PlanNode) -> Severity? {
        // On a one-node plan that node is always 100%, true and useless.
        guard hasActuals, allNodes.count > 1,
              (node.metrics.exclusiveTime ?? 0) >= Self.hotspotMinTime
        else { return nil }
        let share = timeShare(of: node)
        guard share >= Self.hotspotShare else { return nil }
        return share >= Self.severeHotspotShare ? .moderate : .low
    }

    /// The share of the plan's work done by a node and everything beneath it.
    func subtreeShare(of node: PlanNode) -> Double {
        min(1, node.flattened.reduce(0) { $0 + timeShare(of: $1) })
    }
}
