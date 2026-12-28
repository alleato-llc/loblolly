import Foundation

/// Rules about memory, disk, caches and workers.
extension DiagnosticEngine {

    static func resourceFindings(
        _ node: PlanNode,
        in document: ExplainDocument
    ) -> [Diagnostic] {
        var findings: [Diagnostic] = []
        let metrics = node.metrics
        let label = describe(node)

        // --- Sort spilling to disk ------------------------------------------
        if let method = metrics.sortMethod, method.lowercased().contains("external") {
            let spilled = metrics.sortSpaceUsedKB ?? 0
            findings.append(Diagnostic(
                rule: .diskSort,
                severity: spilled >= 50_000 ? .high : .moderate,
                title: "Sort spilled to disk (\(Fmt.kilobytes(spilled)))",
                detail: """
                    Sort method was "\(method)" using \(Fmt.kilobytes(spilled)) of \
                    \(metrics.sortSpaceType?.lowercased() ?? "disk"). Sorting the same rows \
                    in memory takes more than that, because each one carries overhead \
                    that the on-disk form leaves out.
                    """,
                recommendation: "Raise work_mem for this query "
                    + "(SET LOCAL work_mem = '\(suggestedWorkMem(sorting: node, spilledKB: spilled))'), "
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
        let temp = metrics.exclusiveBuffers.tempWritten
        // The batches belong to the Hash, but it is the join above it that
        // writes the probe side out to match them.
        let hashChildSpilled = node.children.contains { ($0.metrics.hashBatches ?? 1) > 1 }
        if Double(temp) >= document.rules[.tempMegabytes] * 128, metrics.sortMethod == nil, (metrics.hashBatches ?? 1) <= 1,
           !hashChildSpilled {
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
        if node.kind == .indexOnlyScan, let fetches = metrics.heapFetches,
           fetches >= document.rules[.heapFetches] {
            // `Heap Fetches` is a total where the row counts are per loop, and it
            // counts rows the filter went on to discard.
            let perLoop = (metrics.actualRows ?? metrics.planRows)
                + (metrics.rowsRemovedByFilter ?? 0)
                + (metrics.rowsRemovedByIndexRecheck ?? 0)
            let rows = max(metrics.acrossLoops(perLoop) ?? perLoop, 1)
            let ratio = fetches / rows
            if ratio >= document.rules[.heapFetchShare] {
                findings.append(Diagnostic(
                    rule: .heapFetches,
                    severity: ratio >= 0.5 ? .moderate : .low,
                    title: "Index-only scan fell back to the heap for "
                        + "\(Fmt.percent(min(ratio, 1))) of rows",
                    detail: """
                        \(Fmt.rows(fetches)) heap fetches against \(Fmt.rows(rows)) rows \
                        read. The visibility map is stale, so the scan had to read table \
                        pages to check row visibility.
                        """,
                    recommendation: "VACUUM \(node.qualifiedRelation ?? "the table") to "
                        + "refresh the visibility map.",
                    nodeID: node.id,
                    metric: Fmt.rows(fetches)))
            }
        }

        // --- Bitmap scans that went lossy -----------------------------------
        // Rows removed by a recheck are not evidence on their own: trigram, GiST
        // and similar indexes always recheck, however exact the bitmap was.
        let lossyBlocks = node.raw["Lossy Heap Blocks"]?.doubleValue ?? 0
        if lossyBlocks > 0,
           let recheck = metrics.acrossLoops(metrics.rowsRemovedByIndexRecheck), recheck > 0 {
            findings.append(Diagnostic(
                rule: .lossyBitmap,
                severity: recheck >= 100_000 ? .moderate : .low,
                title: "Bitmap scan went lossy, rechecking \(Fmt.rows(recheck)) rows",
                detail: """
                    The bitmap outgrew work_mem and degraded to page granularity on \
                    \(Fmt.rows(lossyBlocks)) pages, so every row on them had to be \
                    re-tested. \(Fmt.rows(recheck)) rows \
                    were discarded by that recheck.
                    """,
                recommendation: "Raise work_mem so the bitmap can stay exact.",
                nodeID: node.id,
                metric: Fmt.rows(recheck)))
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
        if Double(metrics.exclusiveBuffers.totalRead) >= document.rules[.ioBlocks] {
            let readTime = metrics.exclusiveIOReadTime ?? 0
            let exclusive = metrics.exclusiveTime ?? 0
            let ioShare = exclusive > 0 ? readTime / exclusive : 0
            if readTime > 0, ioShare >= document.rules[.ioShare] {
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
            if lookups >= document.rules[.memoizeLookups] {
                let hitRatio = hits / lookups
                if hitRatio < document.rules[.memoizeHitRatio] {
                    findings.append(Diagnostic(
                        rule: .memoizeIneffective,
                        severity: .low,
                        title: "Memoize hit ratio is only \(Fmt.percent(hitRatio))",
                        detail: """
                            \(Fmt.rows(hits)) hits against \(Fmt.rows(misses)) misses. The \
                            cache is costing more to maintain than it saves.
                            """,
                        recommendation: "Distinct-value estimates on the cache key are "
                            + "probably wrong. ANALYZE the tables the key comes from, on the "
                            + "outer side of the join.",
                        nodeID: node.id,
                        metric: Fmt.percent(hitRatio)))
                }
            }
        }

        return findings
    }

    /// A work_mem that should hold this sort in memory.
    ///
    /// The size on disk is not the answer. In memory every row also carries a
    /// pointer, a cached key and an allocation header: measured on Postgres 17,
    /// around 50 bytes, which for narrow rows is more than the row itself.
    static func suggestedWorkMem(sorting node: PlanNode, spilledKB: Double) -> String {
        // work_mem is per process and per run, so this stays per loop. The
        // sort's own row count is short if a LIMIT stopped it being read.
        let input = node.flowChildren.first?.metrics.totalActualRows ?? 0
        let rows = max(node.metrics.actualRows ?? 0, input / max(node.metrics.actualLoops, 1))
        let megabytes = (spilledKB + rows * 64 / 1_024) / 1_024
        // Round up to the next power of two, which is how people actually set it.
        var target = 4.0
        while target < megabytes { target *= 2 }
        return target >= 1_024
            ? "\(Int(target / 1_024))GB"
            : "\(Int(target))MB"
    }
}
