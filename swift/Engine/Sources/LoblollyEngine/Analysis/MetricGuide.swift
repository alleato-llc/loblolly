import Foundation

/// Turns raw plan numbers into labelled, explained metrics.
///
/// Explanations depend on the *node*, not just the metric, because EXPLAIN
/// reuses one vocabulary for genuinely different things. `Actual Loops` of 3
/// means "three processes ran this once each" under a `Gather` and "this ran
/// three times" under a `Recursive Union`; self time means real work on a
/// `Sort` and pure plumbing on a `Limit`. Encoding that here keeps every
/// surface -- inspector, card, stat tile -- saying the same thing.
public enum MetricGuide {

    /// Which metric describes the row figure a node card displays.
    ///
    /// A card shows `totalActualRows`, which means "rows across all runs" for a
    /// looping node and plain "rows produced" otherwise -- so the tooltip has
    /// to change with it. That is a fact about plans, not about layout.
    public static func rowsMetricForCard(_ node: PlanNode) -> MetricKind {
        node.metrics.actualLoops > 1 ? .totalRows : .rowsProduced
    }

    /// Every EXPLAIN key the inspector already renders somewhere.
    ///
    /// The raw-field dump subtracts this so it shows only what the app does
    /// *not* model. Derived from `MetricKind.sourceKeys` plus the keys the
    /// header, the conditions list and the tree structure consume, so adding a
    /// metric cannot leave a field displayed twice or silently drop one.
    public static let keysShownElsewhere: Set<String> = {
        var keys = Set(MetricKind.allCases.flatMap(\.sourceKeys))
        // Structural: consumed by the parser, not displayed as a field.
        keys.formUnion(["Plans", "Node Type", "Strategy", "Parallel Aware"])
        // Rendered by the node header.
        keys.formUnion([
            "Relation Name", "Schema", "Alias", "Index Name", "CTE Name",
            "Function Name", "Subplan Name", "Parent Relationship", "Join Type",
        ])
        // Rendered by their own sections.
        keys.formUnion(["Output"])
        keys.formUnion(PlanNode.conditionKeys)
        return keys
    }()

    /// Everything EXPLAIN reported for a node that the app does not model, in
    /// display order.
    ///
    /// The complement of `keysShownElsewhere`, so the inspector's raw dump
    /// never hides what Postgres said and never repeats what it already shows.
    /// Sorted here rather than at the call site: a dictionary has no order, and
    /// picking one is a decision, not a rendering step.
    public static func unmodelledFields(
        of node: PlanNode
    ) -> [(key: String, value: JSONValue)] {
        node.raw
            .filter { !keysShownElsewhere.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { (key: $0.key, value: $0.value) }
    }

    /// All applicable metrics for a node, in display order.
    public static func metrics(
        for node: PlanNode,
        in document: ExplainDocument
    ) -> [MetricPresentation] {
        MetricKind.allCases
            .compactMap { present($0, for: node, in: document) }
            .sorted { lhs, rhs in
                if lhs.kind.group.order != rhs.kind.group.order {
                    return lhs.kind.group.order < rhs.kind.group.order
                }
                return orderWithinGroup(lhs.kind) < orderWithinGroup(rhs.kind)
            }
    }

    /// Applicable metrics grouped into sections, empty sections dropped.
    public static func groupedMetrics(
        for node: PlanNode,
        in document: ExplainDocument
    ) -> [(group: MetricGroup, metrics: [MetricPresentation])] {
        let all = metrics(for: node, in: document)
        return MetricGroup.allCases
            .sorted { $0.order < $1.order }
            .compactMap { group in
                let items = all.filter { $0.kind.group == group }
                return items.isEmpty ? nil : (group, items)
            }
    }

    private static func orderWithinGroup(_ kind: MetricKind) -> Int {
        MetricKind.allCases.firstIndex(of: kind) ?? 0
    }

    /// Returns `nil` when the metric does not apply to this node at all.
    public static func present(
        _ kind: MetricKind,
        for node: PlanNode,
        in document: ExplainDocument
    ) -> MetricPresentation? {
        let m = node.metrics

        switch kind {

        // MARK: Predicted

        // Both are absent when the plan was taken with COSTS off, and a 0 would
        // read as the planner's estimate.
        case .estimatedRows:
            guard node.raw["Plan Rows"] != nil else { return nil }
            return make(kind, "Rows expected", "Plan Rows", Fmt.rows(m.planRows), """
                How many rows the planner believed this node would produce, per \
                execution. Chosen from table statistics before the query ran. \
                Everything above this node -- join order, join strategy, memory \
                sizing -- was decided on the strength of this number.
                """)

        case .estimatedCost:
            guard node.raw["Total Cost"] != nil else { return nil }
            let value = "\(Fmt.rows(m.startupCost))…\(Fmt.rows(m.totalCost))"
            return make(kind, "Estimated cost", "Startup Cost…Total Cost", value, """
                The planner's own cost units -- not milliseconds, and not \
                convertible to them. Only meaningful when compared with other \
                nodes in this same plan. The first figure is the cost before the \
                first row can be emitted; the second is the cost of running to \
                completion. A large gap means this node has to do most of its \
                work before producing anything.
                """)

        case .rowWidth:
            guard m.planWidth > 0 else { return nil }
            return make(kind, "Row size", "Plan Width", "\(m.planWidth) bytes", """
                Estimated average width of each row leaving this node. Multiplied \
                by the row count, this is what has to fit in work_mem for sorts \
                and hash tables -- wide rows spill sooner.
                """)

        // MARK: Measured

        case .selfTime:
            guard let selfTime = m.exclusiveTime else { return nil }
            let (text, structural) = selfTimeExplanation(node, document)
            return make(
                kind, "Time in this node", "Actual Total Time × loops, minus children",
                Fmt.duration(selfTime), text, isStructural: structural)

        case .totalTime:
            guard let total = m.inclusiveTime else { return nil }
            return make(kind, "Time including children", "Actual Total Time × loops",
                        Fmt.duration(total), """
                Everything beneath this node as well as the node itself. This is \
                the elapsed time from starting the subtree to finishing it, so it \
                only tells you where time went when compared with the same figure \
                on the children.
                """)

        case .shareOfWork:
            guard m.exclusiveTime != nil, document.totalWork > 0 else { return nil }
            let share = document.timeShare(of: node)
            // Built separately: a conditional with its own interpolation cannot
            // be nested inside a multi-line literal's interpolation.
            let parallelNote = document.usedParallelWorkers
                ? " That total exceeds the \(Fmt.duration(document.totalTime)) on the clock, "
                    + "because parallel workers run at the same time — so shares are of work "
                    + "done rather than of elapsed time."
                : ""
            return make(kind, "Share of plan work", "derived",
                        Fmt.percent(share, decimals: 1), """
                This node's own time as a fraction of every node's own time added \
                together (\(Fmt.duration(document.totalWork))).\(parallelNote) Shares \
                across the whole plan add up to 100%.
                """,
                        severity: document.hotspotSeverity(for: node))

        case .rowsProduced:
            guard let rows = m.actualRows else { return nil }
            return make(kind, "Rows produced", "Actual Rows", Fmt.rows(rows),
                        rowsExplanation(node, document))

        case .timesExecuted:
            guard m.actualLoops > 1 else { return nil }
            return make(kind, "Times executed", "Actual Loops", Fmt.rows(m.actualLoops),
                        loopsExplanation(node, document))

        case .totalRows:
            guard m.actualLoops > 1, let total = m.totalActualRows else { return nil }
            let inParallel = document.loopsCountProcesses(node)
            return make(kind, inParallel ? "Rows across all processes" : "Rows across all runs",
                        "Actual Rows × Actual Loops", Fmt.rows(total), inParallel
                        ? """
                            Every row this node produced, summed over the \
                            \(Fmt.rows(m.actualLoops)) processes that ran it. This is the \
                            figure that actually flowed to the parent.
                            """
                        : """
                            Every row this node produced across all \
                            \(Fmt.rows(m.actualLoops)) executions.
                            """)

        // MARK: Accuracy

        case .estimateError:
            guard let factor = m.estimationFactor else { return nil }

            // The label is a neutral noun ("Row estimate"), never a polarity
            // word. "Estimate accuracy: none" read as *zero accuracy* -- the
            // exact opposite of the intended "no error" -- because the label and
            // the value carried opposite polarity.
            let label = "Row estimate"
            let rawKey = "Plan Rows vs Actual Rows"
            // Every branch states both numbers, so the verdict is checkable
            // rather than something the app just asserts.
            let comparison =
                "predicted \(Fmt.rows(m.planRows)), actual \(Fmt.rows(m.actualRows))"

            if !document.estimateErrorIsGenuine(node) {
                return make(kind, label, rawKey, "not comparable here", """
                    \(comparison.prefix(1).uppercased() + comparison.dropFirst()) — but \
                    this node produced fewer rows only because a LIMIT above it stopped \
                    reading early, so the gap says nothing about the planner. Nodes below \
                    a blocking node such as a Sort are judged normally, since those run to \
                    completion regardless of the limit.
                    """, isStructural: true)
            }

            if factor < 1.05 {
                return make(kind, label, rawKey, "accurate", """
                    \(comparison.prefix(1).uppercased() + comparison.dropFirst()). The \
                    planner got this right, so the join order, join strategy and memory \
                    sizing it chose above this node rest on sound information.
                    """)
            }

            if factor < 1.1 {
                return make(kind, label, rawKey, "accurate, within 10%", """
                    \(comparison.prefix(1).uppercased() + comparison.dropFirst()) — close \
                    enough that it would not have changed any of the planner's choices.
                    """)
            }

            let direction = m.estimateWasLow ? "too low" : "too high"
            return make(kind, label, rawKey,
                        "\(Fmt.factor(factor)) \(direction)", m.estimateWasLow
                        ? """
                            \(comparison.prefix(1).uppercased() + comparison.dropFirst()). \
                            Under-estimates are the dangerous direction: they lead the \
                            planner to pick nested loops over hash joins and to size hash \
                            tables too small, so the damage shows up in the nodes above \
                            this one rather than here.
                            """
                        : """
                            \(comparison.prefix(1).uppercased() + comparison.dropFirst()). \
                            Over-estimates are usually milder than under-estimates, but can \
                            still cause needless sorts and over-sized hash tables.
                            """,
                        severity: document.estimateSeverity(for: node))

        // MARK: Memory

        case .sortMethod:
            guard let method = m.sortMethod else { return nil }
            let spilled = method.lowercased().contains("external")
            return make(kind, "Sort method", "Sort Method", method, spilled
                        ? """
                            The sort did not fit in work_mem and was written to disk in \
                            runs, then merged back. That is disk I/O the query would not \
                            do at all with enough memory.
                            """
                        : """
                            The sort completed in memory. "top-N heapsort" means a LIMIT \
                            let it keep only the rows it needed rather than sorting \
                            everything.
                            """,
                        severity: spilled ? .moderate : nil)

        case .sortSpace:
            guard let used = m.sortSpaceUsedKB else { return nil }
            let onDisk = m.sortSpaceType?.lowercased().contains("disk") ?? false
            return make(kind, onDisk ? "Sort space on disk" : "Sort space in memory",
                        "Sort Space Used", Fmt.kilobytes(used), onDisk
                        ? "How much temporary disk the sort needed. work_mem would have "
                            + "to be at least this large for the sort to stay in memory."
                        : "How much memory the sort used, comfortably within work_mem.",
                        severity: onDisk ? .moderate : nil)

        case .hashBatches:
            guard let batches = m.hashBatches else { return nil }
            let original = m.originalHashBatches ?? batches
            return make(kind, "Hash batches", "Hash Batches", "\(batches)", batches <= 1
                        ? "The hash table fit in work_mem in a single pass."
                        : (original < batches
                           ? """
                                The hash table outgrew work_mem during execution and was \
                                re-partitioned from \(original) into \(batches) batches on the \
                                fly. That rebuild is wasted work, and it means the planner's \
                                row estimate for the build side was too low.
                                """
                           : """
                                The hash table did not fit in work_mem, so it was split into \
                                \(batches) batches written to and read back from disk.
                                """),
                        severity: batches > 1 ? .moderate : nil)

        case .peakMemory:
            guard let peak = m.peakMemoryUsageKB else { return nil }
            return make(kind, "Peak memory", "Peak Memory Usage", Fmt.kilobytes(peak), """
                The most memory this node held at once. Compare against work_mem: \
                if they are close, this node is on the edge of spilling to disk.
                """)

        // MARK: Data access

        case .sharedHit:
            let blocks = m.exclusiveBuffers.sharedHit
            guard blocks > 0 else { return nil }
            return make(kind, "Read from cache", "Shared Hit Blocks", Fmt.blocks(blocks), """
                Data this node found already in Postgres's shared buffers, costing \
                no disk I/O. \(blocks) blocks of 8 kB.
                """)

        case .sharedRead:
            let blocks = m.exclusiveBuffers.sharedRead
            guard blocks > 0 else { return nil }
            return make(kind, "Read from disk", "Shared Read Blocks", Fmt.blocks(blocks), """
                Data that was not cached and had to be fetched from the operating \
                system or disk. On a repeat run much of this usually becomes cache \
                hits, so timings that lean on this figure will improve on their own.
                """)

        case .sharedDirtied:
            let blocks = m.exclusiveBuffers.sharedDirtied
            guard blocks > 0 else { return nil }
            return make(kind, "Pages dirtied", "Shared Dirtied Blocks", Fmt.blocks(blocks), """
                Pages this node modified, which must eventually be written back to \
                disk. Even a SELECT can dirty pages by setting hint bits on rows it \
                is the first to read after a write.
                """)

        case .sharedWritten:
            let blocks = m.exclusiveBuffers.sharedWritten
            guard blocks > 0 else { return nil }
            return make(kind, "Pages written", "Shared Written Blocks", Fmt.blocks(blocks), """
                Dirty pages this node had to write out itself to free space in \
                shared buffers, rather than leaving them to the background writer. \
                A sign of memory pressure in the buffer cache.
                """)

        case .tempBlocks:
            let blocks = m.exclusiveBuffers.totalTemp
            guard blocks > 0 else { return nil }
            return make(kind, "Temporary files", "Temp Read + Written Blocks",
                        Fmt.blocks(blocks), """
                Scratch data spilled to disk because it did not fit in work_mem, \
                then read back. Unlike table reads this is pure overhead -- with \
                enough memory it would not happen at all.
                """, severity: .moderate)

        case .ioReadTime:
            guard let readTime = m.exclusiveIOReadTime, readTime > 0 else { return nil }
            return make(kind, "Time waiting on disk", "I/O Read Time",
                        Fmt.duration(readTime), """
                Time this node itself spent blocked on reads, summed over any parallel \
                processes. Only recorded when the \
                server has track_io_timing on. Subtract this from the node's own \
                time to see how much was actual computation.
                """)

        case .heapFetches:
            guard let fetches = m.heapFetches, fetches > 0 else { return nil }
            return make(kind, "Heap fetches", "Heap Fetches", Fmt.rows(fetches), """
                An index-only scan still had to visit the table this many times, \
                because the visibility map did not confirm the rows were visible to \
                every transaction. VACUUM refreshes that map and removes these.
                """, severity: .moderate)

        case .rowsRemovedByFilter:
            guard let removed = m.acrossLoops(m.rowsRemovedByFilter), removed > 0
            else { return nil }
            let kept = m.totalActualRows ?? 0
            let ratio = removed / max(kept + removed, 1)
            return make(kind, "Rows read then discarded", "Rows Removed by Filter",
                        Fmt.rows(removed), """
                This node read \(Fmt.rows(kept + removed)) rows and threw away \
                \(Fmt.percent(ratio)) of them. Work spent here is wasted -- an index \
                on the filtered column would let Postgres skip these rows instead of \
                reading and rejecting them.
                """, severity: ratio >= 0.9 ? .moderate : nil)

        // MARK: Parallelism

        case .workers:
            guard let planned = m.workersPlanned else { return nil }
            guard let launched = m.workersLaunched else {
                return make(kind, "Parallel workers", "Workers Planned",
                            "\(planned) planned", """
                    The planner costed this for \(planned) worker\(planned == 1 ? "" : "s") \
                    alongside the leader. How many would really start is only known by \
                    running it with ANALYZE.
                    """)
            }
            return make(kind, "Parallel workers", "Workers Launched / Planned",
                        "\(launched) of \(planned)", launched < planned
                        ? """
                            The plan was costed assuming \(planned) workers but only \
                            \(launched) started, usually because other sessions were using \
                            the worker pool. The real cost is therefore higher than the \
                            planner assumed.
                            """
                        : """
                            \(launched) worker process\(launched == 1 ? "" : "es") ran \
                            alongside the leader. Together they share the rows, so each \
                            handles roughly 1 in \(planned + 1) of them.
                            """,
                        severity: launched < planned ? .moderate : nil)
        }
    }
}
