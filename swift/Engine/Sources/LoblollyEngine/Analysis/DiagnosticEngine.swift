import Foundation

/// Tunable limits for the rules below. Collected here so the thresholds are
/// reviewable in one place rather than buried in the logic.
private enum Threshold {
    /// Share of total runtime that makes a node worth calling out on its own.
    public static let hotspotShare = 0.25
    public static let severeHotspotShare = 0.50
    /// A node has to have taken real time before its share means anything.
    /// Without this, a trivial single-node plan reports "100% of the plan's
    /// work" at high severity for 0.03 ms of index lookup.
    public static let hotspotMinTime = 1.0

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
            findings.append(contentsOf: nodeFindings(node, in: document))
        }
        findings.append(contentsOf: planFindings(document))

        // Worst first; ties broken by node order so the list is stable.
        return findings.sorted {
            if $0.severity != $1.severity { return $0.severity > $1.severity }
            return ($0.nodeID ?? -1) < ($1.nodeID ?? -1)
        }
    }

    // MARK: - Per-node rules

    private static func nodeFindings(
        _ node: PlanNode,
        in document: ExplainDocument
    ) -> [Diagnostic] {
        var findings: [Diagnostic] = []
        let metrics = node.metrics
        let label = describe(node)

        // --- Runtime hotspot ------------------------------------------------
        let share = document.timeShare(of: node)
        // A share needs something to compare against and an absolute size to
        // matter: on a one-node plan that node is always 100%, which is true
        // and useless.
        if document.hasActuals,
           document.allNodes.count > 1,
           (metrics.exclusiveTime ?? 0) >= Threshold.hotspotMinTime,
           share >= Threshold.hotspotShare {
            // Explaining the discrepancy matters here: under parallelism the
            // plan's total work legitimately exceeds the wall clock, and a
            // reader who spots that without explanation assumes a bug.
            let parallelNote = document.usedParallelWorkers
                ? " That is more than the \(Fmt.duration(document.totalTime)) on the clock, "
                    + "because parallel workers do their work concurrently."
                : ""

            findings.append(Diagnostic(
                rule: .hotspot,
                severity: share >= Threshold.severeHotspotShare ? .high : .moderate,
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
        if let baseSeverity = document.estimateSeverity(for: node),
           let factor = metrics.estimationFactor {
            // Only the extreme band is specific to findings: a 1000x error is
            // worth shouting about here even though the card has no louder
            // colour to show it in.
            let severity = factor >= 1_000 ? .critical : baseSeverity
            findings.append(Diagnostic(
                rule: .rowMisestimate,
                severity: metrics.estimateWasLow ? severity : min(severity, .moderate),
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
            let returned = metrics.actualRows ?? metrics.planRows
            let removed = metrics.rowsRemovedByFilter ?? 0
            let examined = returned + removed
            if examined >= Threshold.seqScanMinRows, removed > 0 {
                let discardRatio = removed / max(examined, 1)
                let severity: Severity = discardRatio >= Threshold.wastefulFilterRatio
                    ? (examined >= 500_000 ? .high : .moderate)
                    : .low
                findings.append(Diagnostic(
                    rule: .sequentialScan,
                    severity: severity,
                    title: "Sequential scan on \(node.qualifiedRelation ?? "table") "
                        + "discards \(Fmt.percent(discardRatio)) of rows",
                    detail: """
                        Read \(Fmt.rows(examined)) rows and returned \(Fmt.rows(returned)). \
                        \(node.raw["Filter"]?.stringValue.map { "Filter: \($0)" } ?? "")
                        """.trimmingCharacters(in: .whitespacesAndNewlines),
                    recommendation: "An index on the filtered column(s) would let Postgres "
                        + "skip the rows it is currently reading and throwing away.",
                    nodeID: node.id,
                    metric: Fmt.rows(examined)))
            }
        }

        // --- Sort spilling to disk ------------------------------------------
        if let method = metrics.sortMethod, method.lowercased().contains("external") {
            let spilled = metrics.sortSpaceUsedKB ?? 0
            findings.append(Diagnostic(
                rule: .diskSort,
                severity: spilled >= 50_000 ? .high : .moderate,
                title: "Sort spilled to disk (\(Fmt.kilobytes(spilled)))",
                detail: """
                    Sort method was "\(method)" using \(Fmt.kilobytes(spilled)) of \
                    \(metrics.sortSpaceType?.lowercased() ?? "disk"). An in-memory sort \
                    would need work_mem to be at least this large.
                    """,
                recommendation: "Raise work_mem for this query "
                    + "(SET LOCAL work_mem = '\(suggestedWorkMem(kilobytes: spilled))'), "
                    + "or reduce the number of rows reaching the sort.",
                nodeID: node.id,
                metric: Fmt.kilobytes(spilled)))
        }

        // --- Hash join spilling ---------------------------------------------
        if let batches = metrics.hashBatches, batches > 1 {
            // Re-partitioning mid-run means the planner's memory estimate was
            // wrong, not merely tight -- that is the worse case.
            let repartitioned = (metrics.originalHashBatches ?? batches) < batches
            findings.append(Diagnostic(
                rule: .hashSpill,
                severity: repartitioned ? .high : .moderate,
                title: "Hash spilled to disk across \(batches) batches",
                detail: repartitioned
                    ? """
                        Started with \(metrics.originalHashBatches ?? 1) batch(es) and grew to \
                        \(batches) during execution, so the hash table was rebuilt on the fly. \
                        Peak memory was \(Fmt.kilobytes(metrics.peakMemoryUsageKB ?? 0)).
                        """
                    : """
                        The hash table did not fit in work_mem and was partitioned into \
                        \(batches) batches. Peak memory was \
                        \(Fmt.kilobytes(metrics.peakMemoryUsageKB ?? 0)).
                        """,
                recommendation: "Raise work_mem so the hash fits in one batch, or reduce "
                    + "the row count on the build side of the join.",
                nodeID: node.id,
                metric: "\(batches) batches"))
        }

        // --- Temp file traffic not already explained by a spill -------------
        let temp = metrics.exclusiveBuffers.totalTemp
        if temp > 0, metrics.sortMethod == nil, (metrics.hashBatches ?? 1) <= 1 {
            findings.append(Diagnostic(
                rule: .tempFiles,
                severity: temp >= 10_000 ? .moderate : .low,
                title: "\(label) wrote \(Fmt.blocks(temp)) of temporary files",
                detail: """
                    Temp blocks: \(metrics.exclusiveBuffers.tempRead) read, \
                    \(metrics.exclusiveBuffers.tempWritten) written. Work that does not fit \
                    in memory is being staged on disk.
                    """,
                recommendation: "Raise work_mem, or reduce the volume reaching this node.",
                nodeID: node.id,
                metric: Fmt.blocks(temp)))
        }

        // --- Index-only scans that are not index-only -----------------------
        if node.kind == .indexOnlyScan, let fetches = metrics.heapFetches, fetches > 0 {
            let rows = max(metrics.actualRows ?? metrics.planRows, 1)
            let ratio = fetches / rows
            if ratio >= Threshold.heapFetchRatio {
                findings.append(Diagnostic(
                    rule: .heapFetches,
                    severity: ratio >= 0.5 ? .moderate : .low,
                    title: "Index-only scan fell back to the heap for "
                        + "\(Fmt.percent(min(ratio, 1))) of rows",
                    detail: """
                        \(Fmt.rows(fetches)) heap fetches against \(Fmt.rows(rows)) rows \
                        returned. The visibility map is stale, so the scan had to read table \
                        pages to check row visibility.
                        """,
                    recommendation: "VACUUM \(node.qualifiedRelation ?? "the table") to "
                        + "refresh the visibility map.",
                    nodeID: node.id,
                    metric: Fmt.rows(fetches)))
            }
        }

        // --- Bitmap scans that went lossy -----------------------------------
        if let recheck = metrics.rowsRemovedByIndexRecheck, recheck > 0 {
            findings.append(Diagnostic(
                rule: .lossyBitmap,
                severity: recheck >= 100_000 ? .moderate : .low,
                title: "Bitmap scan went lossy, rechecking \(Fmt.rows(recheck)) rows",
                detail: """
                    The bitmap outgrew work_mem and degraded to page granularity, so every \
                    row on the matching pages had to be re-tested. \(Fmt.rows(recheck)) rows \
                    were discarded by that recheck.
                    """,
                recommendation: "Raise work_mem so the bitmap can stay exact.",
                nodeID: node.id,
                metric: Fmt.rows(recheck)))
        }

        // --- Nested loops driving an expensive inner side -------------------
        if node.kind == .nestedLoop, let inner = node.innerChild {
            let iterations = inner.metrics.actualLoops
            if iterations >= Threshold.nestedLoopIterations,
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

        // --- Filters doing most of the work ---------------------------------
        if node.kind != .seqScan, let removed = metrics.rowsRemovedByFilter,
           removed >= Threshold.filterMinRowsRemoved {
            let returned = metrics.actualRows ?? 0
            let ratio = removed / max(returned + removed, 1)
            if ratio >= Threshold.wastefulFilterRatio {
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
        if let removed = metrics.rowsRemovedByJoinFilter,
           removed >= Threshold.filterMinRowsRemoved {
            let returned = metrics.actualRows ?? 0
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

        // --- Parallelism that did not materialise ---------------------------
        if let planned = metrics.workersPlanned,
           let launched = metrics.workersLaunched,
           launched < planned {
            findings.append(Diagnostic(
                rule: .parallelShortfall,
                severity: launched == 0 ? .moderate : .low,
                title: "Only \(launched) of \(planned) parallel workers started",
                detail: """
                    The plan was costed assuming \(planned) workers. Running with \(launched) \
                    means the real cost is higher than the planner assumed.
                    """,
                recommendation: "Other sessions were using the worker pool. Raise "
                    + "max_parallel_workers / max_worker_processes if this is persistent.",
                nodeID: node.id,
                metric: "\(launched)/\(planned)"))
        }

        // --- Waiting on disk -------------------------------------------------
        if metrics.exclusiveBuffers.totalRead >= Threshold.ioMinBlocks {
            let readTime = metrics.ioReadTime ?? 0
            let exclusive = metrics.exclusiveTime ?? 0
            let ioShare = exclusive > 0 ? readTime / exclusive : 0
            if readTime > 0, ioShare >= Threshold.ioTimeShare {
                findings.append(Diagnostic(
                    rule: .ioBound,
                    severity: ioShare >= 0.6 ? .moderate : .low,
                    title: "\(label) spent \(Fmt.percent(min(ioShare, 1))) of its time on disk reads",
                    detail: """
                        Read \(Fmt.blocks(metrics.exclusiveBuffers.totalRead)) from outside \
                        shared buffers, waiting \(Fmt.duration(readTime)).
                        """,
                    recommendation: "The data is not cached. A larger shared_buffers, or a "
                        + "warm cache, would remove this wait.",
                    nodeID: node.id,
                    metric: Fmt.duration(readTime)))
            }
        }

        // --- Memoize that is not paying for itself --------------------------
        if node.kind == .memoize {
            let hits = node.raw["Cache Hits"]?.doubleValue ?? 0
            let misses = node.raw["Cache Misses"]?.doubleValue ?? 0
            let lookups = hits + misses
            if lookups >= 1_000 {
                let hitRatio = hits / lookups
                if hitRatio < Threshold.memoizeHitRatio {
                    findings.append(Diagnostic(
                        rule: .memoizeIneffective,
                        severity: .low,
                        title: "Memoize hit ratio is only \(Fmt.percent(hitRatio))",
                        detail: """
                            \(Fmt.rows(hits)) hits against \(Fmt.rows(misses)) misses. The \
                            cache is costing more to maintain than it saves.
                            """,
                        recommendation: "Distinct-value estimates on the cache key are "
                            + "probably wrong. ANALYZE the inner relation.",
                        nodeID: node.id,
                        metric: Fmt.percent(hitRatio)))
                }
            }
        }

        return findings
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
                metric: Fmt.duration(planning)))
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
                    metric: Fmt.duration(triggerTime)))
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
                    metric: Fmt.duration(jitTime)))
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
    private static func describe(_ node: PlanNode) -> String {
        if let subject = node.subject {
            return "\(node.title) on \(subject)"
        }
        return node.title
    }

    /// Rounds a spill size up to a sensible work_mem value to suggest.
    private static func suggestedWorkMem(kilobytes: Double) -> String {
        let megabytes = max(4, kilobytes / 1_024)
        // Round up to the next power of two, which is how people actually set it.
        var target = 4.0
        while target < megabytes * 1.3 { target *= 2 }
        return target >= 1_024
            ? "\(Int(target / 1_024))GB"
            : "\(Int(target))MB"
    }
}
