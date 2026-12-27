import Foundation

/// The prose half of `MetricGuide`.
///
/// Separated because it is a different job from deciding which metrics apply:
/// this is where a metric's meaning is made node-aware — why `Actual Loops` of
/// 3 reads as "three processes" under a Gather and "three re-runs" under a
/// Recursive Union, and why a Limit's self time carries no signal at all.
extension MetricGuide {

    // MARK: - Node-aware explanation bodies

    /// Self time means something different on almost every node type, and on
    /// some it means nothing at all.
    public static func selfTimeExplanation(
        _ node: PlanNode,
        _ document: ExplainDocument
    ) -> (String, Bool) {
        let childTime = node.children.compactMap(\.metrics.inclusiveTime).reduce(0, +)
        let below = Fmt.duration(childTime)

        switch node.kind {
        case .limit:
            return ("""
                Near zero by design. A Limit only counts rows and stops pulling; it \
                does no work of its own. Almost all of the \(below) underneath it \
                belongs to its child. Nothing about this node's performance can be \
                read from this number.
                """, true)

        case .gather, .gatherMerge:
            return ("""
                Near zero by design. A Gather only collects rows from parallel \
                workers; the real work is the \(below) in the subtree beneath it, \
                spread across those workers.
                """, true)

        case .result, .projectSet:
            return ("""
                Near zero by design. This node just evaluates an expression per row \
                and passes it on.
                """, true)

        case .materialize, .memoize:
            return ("""
                Time spent stashing rows so they can be replayed cheaply, rather \
                than producing them. Useful when the parent re-reads this subtree \
                many times.
                """, false)

        case .sort, .incrementalSort:
            return ("""
                Time spent comparing and ordering rows, excluding the \(below) it \
                took to produce them. A sort must consume its whole input before it \
                can emit the first row.
                """, false)

        case .hash:
            return ("""
                Time spent building the hash table from the \(below) subtree beneath \
                it. This is the build side of a hash join.
                """, false)

        case .hashJoin, .mergeJoin, .nestedLoop:
            return ("""
                Join bookkeeping only -- matching rows from the two inputs. The cost \
                of producing those inputs (\(below)) sits on the child nodes, not here.
                """, false)

        case .seqScan, .indexScan, .indexOnlyScan, .bitmapHeapScan, .bitmapIndexScan,
             .tidScan, .foreignScan, .sampleScan:
            return ("""
                Time spent reading pages and applying this node's own filters. For a \
                scan this is genuine work and usually the honest place to look first.
                """, false)

        case .aggregate, .hashAggregate, .groupAggregate, .windowAgg:
            return ("""
                Time spent grouping rows and computing aggregates, excluding the \
                \(below) spent producing the input.
                """, false)

        default:
            return ("""
                Time spent in this node alone. The \(below) spent in the subtree \
                beneath it is excluded, so this attributes cost to the node that \
                actually incurred it.
                """, false)
        }
    }

    /// The metric most likely to be misread. See `parallelSubtreeNodeIDs`.
    public static func loopsExplanation(
        _ node: PlanNode,
        _ document: ExplainDocument
    ) -> String {
        let loops = Fmt.rows(node.metrics.actualLoops)

        if let processes = document.processesByNode[node.id],
           !document.loopsCountProcesses(node) {
            return """
                Re-run \(loops) times in total, spread over \(processes) parallel \
                processes: typically the inner side of a join, run once for every row \
                its process got from the outer side. Row counts and timings are per \
                execution.
                """
        }

        if document.loopsCountProcesses(node) {
            let workers = Int(node.metrics.actualLoops) - 1
            return """
                This did not run \(loops) times over. It ran once in each of \(loops) \
                processes — \(workers) parallel worker\(workers == 1 ? "" : "s") plus \
                the leader — at the same time. Row counts and timings shown for this \
                node are the average per process, so multiply by \(loops) for the \
                totals that reached the parent.
                """
        }

        if node.parentRelationship == "Inner" {
            return """
                The inner side of a join, re-run \(loops) times: once for every row \
                arriving from the outer side. This multiplier is what makes a nested \
                loop expensive when the outer row count is larger than the planner \
                expected. Row counts and timings are per execution.
                """
        }

        if node.parentRelationship == "InitPlan" || node.parentRelationship == "SubPlan" {
            return """
                A subplan, evaluated \(loops) times — typically once per row of the \
                query that references it. Figures shown are per execution.
                """
        }

        return """
            This node genuinely ran \(loops) separate times, for instance once per \
            level of a recursive query. Row counts and timings are the average of a \
            single execution, not the total.
            """
    }

    public static func rowsExplanation(
        _ node: PlanNode,
        _ document: ExplainDocument
    ) -> String {
        var text: String

        if document.loopsCountProcesses(node),
           node.metrics.actualLoops > 1 {
            text = """
                The average number of rows produced by each of the \
                \(Fmt.rows(node.metrics.actualLoops)) parallel processes, not the total. \
                Across all of them \(Fmt.rows(node.metrics.totalActualRows)) rows reached \
                the parent.
                """
        } else if node.metrics.actualLoops > 1 {
            text = """
                The average per execution, across \(Fmt.rows(node.metrics.actualLoops)) \
                runs — \(Fmt.rows(node.metrics.totalActualRows)) rows in total.
                """
        } else {
            text = "How many rows this node actually emitted to its parent."
        }

        if document.truncatedByLimit.contains(node.id) {
            text += " A LIMIT above stopped this node early, so this is what was "
                + "consumed rather than what it could have produced."
        }
        return text
    }

    // MARK: - Construction

    public static func make(
        _ kind: MetricKind,
        _ label: String,
        _ rawKey: String,
        _ value: String,
        _ explanation: String,
        isStructural: Bool = false,
        severity: Severity? = nil
    ) -> MetricPresentation {
        MetricPresentation(
            kind: kind,
            label: label,
            rawKey: rawKey,
            value: value,
            // Multi-line string literals keep the source readable but leave hard
            // wraps and indentation in the text; tooltips should reflow instead.
            explanation: explanation.reflowed(),
            isStructural: isStructural,
            severity: severity)
    }
}

private extension String {
    /// Collapses the line breaks and indentation that multi-line literals leave
    /// behind, so tooltips wrap to their container instead of to the source.
    func reflowed() -> String {
        split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
