import Foundation

/// The single verdict on a node's row-estimate error.
///
/// This exists because the same judgement is rendered in four places -- the
/// badge on the canvas card, the finding in the list, the accuracy row in the
/// inspector and the stat tile in the summary -- and each of them used to
/// compare `estimationFactor` against its own copy of `10` and `100`. That
/// duplication has already produced a visible bug twice in this codebase: a
/// card showing a red `180x` badge for an error the analysis had deliberately
/// suppressed.
///
/// Views must ask for a `Severity` and colour by it. They must not compare
/// factors themselves.
///
/// Lives in `Analysis` rather than `Model` so that `ExplainDocument` does not
/// have to know about `Severity`.
extension ExplainDocument {

    /// Row-estimate errors below this are ordinary planner approximation.
    public static let misestimateFactor = 10.0
    /// Above this the planner was working from badly wrong information.
    public static let severeMisestimateFactor = 100.0
    /// And above this it might as well have been guessing.
    public static let extremeMisestimateFactor = 1_000.0
    /// Being "20x off" on five rows is noise; the absolute numbers have to
    /// matter before the error does.
    public static let misestimateMinRows = 100.0

    /// How serious this node's row-estimate error is, or `nil` when it is not
    /// worth surfacing at all.
    ///
    /// `nil` covers three separate cases, all of which mean "do not show a
    /// badge, do not raise a finding, do not colour anything":
    /// no measurement, an error the planner is not responsible for (see
    /// `estimateErrorIsGenuine`), or one too small or on too few rows to care
    /// about.
    public func estimateSeverity(for node: PlanNode) -> Severity? {
        guard let factor = node.metrics.estimationFactor,
              estimateErrorIsGenuine(node),
              factor >= Self.misestimateFactor,
              max(node.metrics.actualRows ?? 0, node.metrics.planRows)
                  >= Self.misestimateMinRows
        else { return nil }
        // An overestimate wastes some memory or picks a sort that was not
        // needed. An underestimate is what turns into a nested loop run a
        // million times, so only that direction goes past moderate.
        guard node.metrics.estimateWasLow else { return .moderate }
        if factor >= Self.extremeMisestimateFactor { return .critical }
        return factor >= Self.severeMisestimateFactor ? .high : .moderate
    }
}
