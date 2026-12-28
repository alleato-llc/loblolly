import Foundation

/// Tunable limits for the rules below. Collected here so the thresholds are
/// reviewable in one place rather than buried in the logic.
enum Threshold {
    /// Rows a sequential scan must touch before a missing index is worth
    /// mentioning. Below this, a seq scan is usually the right plan.
    public static let seqScanMinRows = 10_000.0
    /// A filter this selective means most of the scan was wasted work.
    public static let wastefulFilterRatio = 0.90
    public static let filterMinRowsRemoved = 10_000.0

    /// Inner-side iterations before a nested loop is suspicious.
    public static let nestedLoopIterations = 10_000.0

    /// Fraction of an index-only scan's rows that may miss the visibility map
    /// before it stops being "index only" in any useful sense.
    public static let heapFetchRatio = 0.10
    /// Below this, however large the ratio, there is no time to be won.
    public static let heapFetchMin = 1_000.0

    /// 1MB of temporary files. Less is a buffer being flushed, not a problem.
    public static let tempMinBlocks = 128

    /// Blocks read from disk before I/O is worth attributing.
    public static let ioMinBlocks = 1_000
    /// Share of a node's time spent waiting on reads.
    public static let ioTimeShare = 0.30

    /// Memoize is only earning its keep above this hit ratio.
    public static let memoizeHitRatio = 0.50

    public static let triggerShare = 0.10
    public static let jitShare = 0.20
}

/// Turns a parsed plan into a ranked list of findings.
///
/// Every rule is independent and reads only from precomputed `NodeMetrics`, so
/// adding one is a local change. Rules deliberately stay quiet on small
/// numbers: a plan with nothing wrong should produce an empty list, not a wall
/// of technically-true trivia.
public enum DiagnosticEngine {

    public static func analyze(_ document: ExplainDocument) -> [Diagnostic] {
        var findings: [Diagnostic] = []

        if !document.hasActuals {
            findings.append(Diagnostic(
                rule: .noAnalyze,
                severity: .info,
                title: "Plan was not run with ANALYZE",
                detail: """
                    Everything shown is the planner's estimate. Row counts, \
                    timings and buffer usage are unavailable, so estimation \
                    errors and spills cannot be detected.
                    """,
                recommendation: "Re-run with EXPLAIN (ANALYZE, BUFFERS) to execute "
                    + "the query and capture real measurements.",
                nodeID: nil,
                metric: nil))
        }

        for node in document.allNodes {
            let found = workFindings(node, in: document) + resourceFindings(node, in: document)
            findings.append(contentsOf: found.map { finding in
                var finding = finding
                finding.share = stake(of: finding.rule, at: node, in: document)
                finding.affectedNodeIDs = [node.id]
                return finding
            })
        }
        findings.append(contentsOf: planFindings(document))

        return ranked(groupingPartitions(findings, in: document))
    }

    /// How much of the plan's work a finding on `node` is about.
    ///
    /// Usually the node's own. Two rules describe a cost that lands elsewhere:
    /// a nested loop's is in the inner side it repeats, and a hash that spills
    /// makes the join above it write and re-read the other input.
    private static func stake(
        of rule: RuleID,
        at node: PlanNode,
        in document: ExplainDocument
    ) -> Double {
        switch rule {
        case .nestedLoopBlowup:
            return node.innerChild.map(document.subtreeShare(of:)) ?? 0
        case .hashSpill:
            let join = document.allNodes.first { parent in
                parent.kind == .hashJoin && parent.children.contains { $0.id == node.id }
            }
            return document.timeShare(of: node) + (join.map(document.timeShare(of:)) ?? 0)
        default:
            return document.timeShare(of: node)
        }
    }

    // MARK: - Whole-plan rules

    private static func planFindings(_ document: ExplainDocument) -> [Diagnostic] {
        var findings: [Diagnostic] = []

        if let planning = document.planningTime,
           let execution = document.executionTime,
           planning > execution, planning > 5 {
            findings.append(Diagnostic(
                rule: .planningDominates,
                severity: .moderate,
                title: "Planning took longer than execution",
                detail: """
                    Planning \(Fmt.duration(planning)) versus execution \
                    \(Fmt.duration(execution)). For a query run often, the planner is now \
                    the bottleneck.
                    """,
                recommendation: "Consider a prepared statement so the plan is reused, or "
                    + "simplify the query -- planning cost grows quickly with the number of "
                    + "joined relations.",
                nodeID: nil,
                metric: Fmt.duration(planning),
                // Longer than the whole execution, by definition.
                share: 1))
        }

        if let execution = document.executionTime, execution > 0, !document.triggers.isEmpty {
            let triggerTime = document.triggers.reduce(0) { $0 + $1.time }
            let share = triggerTime / execution
            if share >= Threshold.triggerShare {
                let worst = document.triggers.max { $0.time < $1.time }
                findings.append(Diagnostic(
                    rule: .triggerOverhead,
                    severity: share >= 0.4 ? .moderate : .low,
                    title: "Triggers account for \(Fmt.percent(share)) of runtime",
                    detail: """
                        \(Fmt.duration(triggerTime)) across \(document.triggers.count) \
                        trigger(s). Slowest: \(worst?.name ?? "unknown") at \
                        \(Fmt.duration(worst?.time)).
                        """,
                    recommendation: "Trigger time is invisible in the plan tree. Check "
                        + "foreign keys without indexes on the referencing side.",
                    nodeID: nil,
                    metric: Fmt.duration(triggerTime),
                    share: min(share, 1)))
            }
        }

        if let jit = document.jit, let execution = document.executionTime, execution > 0 {
            let jitTime = jit["Timing"]?.objectValue?["Total"]?.doubleValue ?? 0
            let share = jitTime / execution
            if share >= Threshold.jitShare {
                findings.append(Diagnostic(
                    rule: .jitOverhead,
                    severity: .moderate,
                    title: "JIT compilation is \(Fmt.percent(share)) of runtime",
                    detail: """
                        \(Fmt.duration(jitTime)) spent compiling \
                        \(jit["Functions"]?.intValue ?? 0) functions. JIT pays off on long \
                        queries; on short ones it is pure overhead.
                        """,
                    recommendation: "Raise jit_above_cost, or SET jit = off for this query.",
                    nodeID: nil,
                    metric: Fmt.duration(jitTime),
                    share: min(share, 1)))
            }
        }

        return findings
    }

    // MARK: - Helpers

    /// A short human name for a node, used in finding titles.
    ///
    /// Uses `title`, not `nodeType`, so this matches the card on the canvas and
    /// the inspector header exactly. A plan can contain both a "Hash Join" and
    /// a "Parallel Hash Join"; naming a finding after the bare node type points
    /// the reader at the wrong one.
    static func describe(_ node: PlanNode) -> String {
        if let subject = node.subject {
            return "\(node.title) on \(subject)"
        }
        return node.title
    }
}
