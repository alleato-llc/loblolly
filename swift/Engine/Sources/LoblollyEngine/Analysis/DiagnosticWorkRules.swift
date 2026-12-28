import Foundation

/// Rules about work done, and work that need not have been.
///
/// Row counts here are totals across loops. EXPLAIN reports averages, and a
/// threshold compared against an average misses exactly the node that is
/// expensive because it ran many times.
extension DiagnosticEngine {

    static func workFindings(
        _ node: PlanNode,
        in document: ExplainDocument
    ) -> [Diagnostic] {
        var findings: [Diagnostic] = []
        let metrics = node.metrics
        let label = describe(node)

        // --- Runtime hotspot ------------------------------------------------
        if let severity = document.hotspotSeverity(for: node) {
            let share = document.timeShare(of: node)
            // Explaining the discrepancy matters here: under parallelism the
            // plan's total work legitimately exceeds the wall clock, and a
            // reader who spots that without explanation assumes a bug.
            let parallelNote = document.usedParallelWorkers
                && document.totalWork > (document.totalTime ?? 0)
                ? " The total is more than the \(Fmt.duration(document.totalTime)) on the clock, "
                    + "because parallel workers do their work concurrently."
                : ""

            findings.append(Diagnostic(
                rule: .hotspot,
                severity: severity,
                title: "\(label) is \(Fmt.percent(share)) of the plan's work",
                detail: """
                    This node spent \(Fmt.duration(metrics.exclusiveTime)) on its own work, \
                    out of \(Fmt.duration(document.totalWork)) across the whole \
                    plan.\(parallelNote)
                    """,
                recommendation: nil,
                nodeID: node.id,
                metric: Fmt.percent(share)))
        }

        // --- Row estimation -------------------------------------------------
        // `estimateSeverity` owns the thresholds and the "is this the
        // planner's fault?" test, so the finding, the badge and the inspector
        // can never disagree about whether an error counts.
        if let severity = document.estimateSeverity(for: node),
           let factor = metrics.estimationFactor {
            findings.append(Diagnostic(
                rule: .rowMisestimate,
                severity: severity,
                title: "\(label) row estimate is \(Fmt.factor(factor)) too \(metrics.estimateWasLow ? "low" : "high")",
                detail: """
                    Planner expected \(Fmt.rows(metrics.planRows)) rows per loop but got \
                    \(Fmt.rows(metrics.actualRows)).
                    """,
                recommendation: metrics.estimateWasLow
                    ? "Underestimates push the planner toward nested loops and undersized "
                        + "hashes. Run ANALYZE on the underlying tables; if the columns are "
                        + "correlated, add CREATE STATISTICS."
                    : "Overestimates can cause needless sorts and hash joins. Run ANALYZE "
                        + "on the underlying tables.",
                nodeID: node.id,
                metric: Fmt.factor(factor)))
        }

        // --- Sequential scans -----------------------------------------------
        if node.kind == .seqScan {
            // Totals over every loop: a scan of 9k rows run 200 times on the
            // inner side of a join read 1.8M rows, not 9k.
            let returned = metrics.totalActualRows ?? metrics.planRows
            let removed = metrics.acrossLoops(metrics.rowsRemovedByFilter) ?? 0
            let examined = returned + removed
            if examined >= document.rules[.seqScanRows],
               removed / examined >= document.rules[.seqScanDiscarded] {
                let discardRatio = removed / examined
                // Say why more rows were read than the table holds. Not for a
                // parallel-aware scan: that shares one pass between processes.
                let times: String
                if !document.loopsCountProcesses(node), metrics.actualLoops > 1 {
                    times = ", over \(Fmt.rows(metrics.actualLoops)) runs"
                } else if !node.parallelAware, metrics.actualLoops > 1 {
                    times = ", because each of \(Fmt.rows(metrics.actualLoops)) "
                        + "processes scanned the whole table"
                } else {
                    times = ""
                }
                findings.append(Diagnostic(
                    rule: .sequentialScan,
                    severity: examined >= 500_000 ? .high : .moderate,
                    title: "Sequential scan on \(node.qualifiedRelation ?? "table") "
                        + "discards \(Fmt.percent(discardRatio)) of rows",
                    detail: """
                        Read \(Fmt.rows(examined)) rows and returned \(Fmt.rows(returned))\
                        \(times). \
                        \(node.raw["Filter"]?.stringValue.map { "Filter: \($0)" } ?? "")
                        """.trimmingCharacters(in: .whitespacesAndNewlines),
                    recommendation: "An index on the filtered column(s) would let Postgres "
                        + "skip the rows it is currently reading and throwing away.",
                    nodeID: node.id,
                    metric: Fmt.rows(examined)))
            }
        }

        // --- Filters doing most of the work ---------------------------------
        if node.kind != .seqScan,
           let removed = metrics.acrossLoops(metrics.rowsRemovedByFilter),
           removed >= document.rules[.filterRows] {
            let returned = metrics.totalActualRows ?? 0
            let ratio = removed / max(returned + removed, 1)
            if ratio >= document.rules[.filterDiscarded] {
                findings.append(Diagnostic(
                    rule: .filterDiscard,
                    severity: .low,
                    title: "\(label) filters out \(Fmt.percent(ratio)) of what it reads",
                    detail: "Discarded \(Fmt.rows(removed)) rows, kept \(Fmt.rows(returned)).",
                    recommendation: "Push the predicate into an index condition so the rows "
                        + "are never read.",
                    nodeID: node.id,
                    metric: Fmt.rows(removed)))
            }
        }

        // --- Join conditions evaluated as filters ---------------------------
        if let removed = metrics.acrossLoops(metrics.rowsRemovedByJoinFilter),
           removed >= document.rules[.joinFilterRows] {
            let returned = metrics.totalActualRows ?? 0
            findings.append(Diagnostic(
                rule: .joinFilterDiscard,
                severity: removed >= 1_000_000 ? .moderate : .low,
                title: "\(label) discards \(Fmt.rows(removed)) rows in its join filter",
                detail: """
                    The join produced \(Fmt.rows(returned + removed)) candidate pairs and \
                    threw away \(Fmt.rows(removed)) of them. Conditions evaluated as a join \
                    filter cannot use an index.
                    """,
                recommendation: "Express the condition as an equality on indexed columns so "
                    + "it becomes a hash or index condition instead of a post-join filter.",
                nodeID: node.id,
                metric: Fmt.rows(removed)))
        }

        // --- Nested loops driving an expensive inner side -------------------
        if node.kind == .nestedLoop, let inner = node.innerChild {
            let iterations = inner.metrics.actualLoops
            if iterations >= document.rules[.nestedLoopRepeats],
               let innerTime = inner.metrics.inclusiveTime,
               document.timeShare(of: inner) >= 0.15 || innerTime >= 100 {
                findings.append(Diagnostic(
                    rule: .nestedLoopBlowup,
                    severity: iterations >= 100_000 ? .high : .moderate,
                    title: "Nested loop runs its inner side \(Fmt.rows(iterations)) times",
                    detail: """
                        \(describe(inner)) executed \(Fmt.rows(iterations)) times for a total \
                        of \(Fmt.duration(innerTime)). Nested loops are only cheap when the \
                        inner side is a fast indexed lookup.
                        """,
                    recommendation: "Usually caused by an underestimated outer row count. "
                        + "Fix the estimate, add an index on the inner join key, or let the "
                        + "planner choose a hash join.",
                    nodeID: node.id,
                    metric: Fmt.rows(iterations)))
            }
        }

        return findings
    }
}
