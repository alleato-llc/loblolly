import Foundation

/// A fully parsed `EXPLAIN` result: the plan tree plus everything Postgres
/// reports around it.
public struct ExplainDocument: Sendable, Hashable {
    public let root: PlanNode
    public let planningTime: Double?
    public let executionTime: Double?
    public let planningBuffers: BufferUsage?
    public let triggers: [TriggerReport]
    /// Non-default settings in effect, from `EXPLAIN (SETTINGS)`.
    public let settings: [String: String]
    public let jit: [String: JSONValue]?
    public let queryIdentifier: String?

    /// The query this plan came from. Set by whoever ran the EXPLAIN; a pasted
    /// plan may not have one, in which case query linking is unavailable.
    public var queryText: String?

    /// Foreign keys nobody indexed, when the server was asked. The plan does not
    /// say, and only shows the time that checking one takes.
    public var unindexedForeignKeys: [ForeignKey] = []

    /// Which rules to apply, and from where. Here and not an argument to the
    /// engine, because a node's badge and the summary go by them too, and must
    /// not say otherwise than the findings.
    public var rules = RuleSettings()

    /// Every node, depth-first. Materialised once at parse time because the
    /// canvas asks for it on every frame.
    public let allNodes: [PlanNode]

    /// Nodes sitting beneath a `Limit`, whose output was cut short.
    ///
    /// These routinely produce far fewer rows than the planner predicted, but
    /// that is the `LIMIT` doing its job, not a bad estimate: a `Sort` under
    /// `LIMIT 20` stops after 20 rows. Reporting those as estimation errors
    /// buries the real ones, so the rules discount over-estimates here.
    /// Under-estimates remain meaningful -- a limit cannot cause those.
    public let truncatedByLimit: Set<Int>

    /// Nodes inside a `Gather` or `Gather Merge` subtree, and how many
    /// processes ran it.
    ///
    /// This is what makes `Actual Loops` readable. Inside a parallel subtree,
    /// loops usually counts the *processes* that ran the node -- 3 means two
    /// workers plus the leader each ran it once -- and the reported row counts
    /// and timings are per-process averages. Everywhere else, loops counts
    /// genuine re-execution: once per outer row on a nested loop's inner side,
    /// or once per recursion level under a `Recursive Union`.
    ///
    /// The two combine: the inner side of a nested loop *under* a Gather is
    /// re-executed in every process, and its loops are the sum. Hence a count
    /// and not a set; see `loopsCountProcesses`.
    public let processesByNode: [Int: Int]

    public var parallelSubtreeNodeIDs: Set<Int> { Set(processesByNode.keys) }

    /// Whether this node's loops are processes that ran it once each, as
    /// opposed to repeated executions.
    public func loopsCountProcesses(_ node: PlanNode) -> Bool {
        guard let processes = processesByNode[node.id] else { return false }
        return node.metrics.actualLoops <= Double(processes)
    }

    /// Total work done across every node, in node-milliseconds.
    ///
    /// This is deliberately *not* `executionTime`. Below a `Gather`, Postgres
    /// reports per-worker averages, so a node's contribution is its time times
    /// its loop count -- which sums worker time while wall-clock execution time
    /// does not. Measuring shares against wall time therefore lets a parallel
    /// plan's percentages add up to well over 100%.
    ///
    /// Summing the per-node exclusive times gives a denominator consistent with
    /// the numerators, so shares always total 100% and mean "share of the work
    /// this plan did". For a serial plan this equals execution time.
    public let totalWork: Double

    /// Whether the plan was produced with ANALYZE. Without it there are no
    /// actual rows or timings and roughly half the diagnostics do not apply.
    public var hasActuals: Bool { root.metrics.actualRows != nil }

    /// Total wall time we can attribute to execution. Falls back to the root
    /// node's own time when SUMMARY was off.
    public var totalTime: Double? {
        executionTime ?? root.metrics.inclusiveTime
    }

    /// Execution plus planning, which is what the user actually waited for.
    public var wallTime: Double? {
        guard let totalTime else { return nil }
        return totalTime + (planningTime ?? 0)
    }

    /// Non-default settings in a stable order, alphabetical by name.
    ///
    /// `settings` is a dictionary and so has no order at all; iterating it
    /// directly would shuffle the list between runs. Choosing the order is a
    /// decision, which makes it the model's job rather than the view's.
    public var sortedSettings: [(key: String, value: String)] {
        settings.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
    }

    /// Nodes ranked by the time spent in the node itself, worst first.
    public var nodesByExclusiveTime: [PlanNode] {
        allNodes
            .filter { $0.metrics.exclusiveTime != nil }
            .sorted { ($0.metrics.exclusiveTime ?? 0) > ($1.metrics.exclusiveTime ?? 0) }
    }

    /// Whether this node's estimation error reflects a real planner mistake.
    ///
    /// The single source of truth for that judgement — the rules, the summary,
    /// the node card's badge and the inspector all ask this, so the canvas can
    /// never show a scary multiplier for something the analysis has decided to
    /// ignore. Callers still apply their own magnitude thresholds on top.
    public func estimateErrorIsGenuine(_ node: PlanNode) -> Bool {
        guard node.metrics.estimationFactor != nil else { return false }
        // A LIMIT can only ever cut a node short, so an over-estimate beneath
        // one is the limit working. An under-estimate still means the planner
        // was wrong.
        if node.metrics.estimateWasLow { return true }
        if truncatedByLimit.contains(node.id) { return false }
        // Where there is nothing to be found, a planner that expected some was not
        // wrong about the data: it cannot know that a value is missing.
        return !(node.metrics.totalActualRows == 0 && returnedNothing)
    }

    /// Whether the statement found nothing. A write reports no rows of its own, so
    /// for one it is what it was given.
    private var returnedNothing: Bool {
        let top = root.nodeType == "ModifyTable" ? root.flowChildren.first ?? root : root
        return top.metrics.totalActualRows == 0
    }

    /// A node's share of all the work the plan did, 0...1.
    public func timeShare(of node: PlanNode) -> Double {
        guard totalWork > 0, let exclusive = node.metrics.exclusiveTime else { return 0 }
        return min(1, max(0, exclusive / totalWork))
    }

    /// True when the plan ran with parallel workers, in which case total work
    /// exceeds wall-clock time and the two should not be conflated in prose.
    public var usedParallelWorkers: Bool {
        allNodes.contains { ($0.metrics.workersLaunched ?? 0) > 0 }
    }

    /// A node's share of total estimated cost, used when there are no actuals.
    public func costShare(of node: PlanNode) -> Double {
        let total = root.metrics.totalCost
        guard total > 0 else { return 0 }
        return min(1, max(0, node.metrics.exclusiveCost / total))
    }

    /// The value the canvas uses to size a node's visual weight: real time when
    /// we have it, estimated cost otherwise.
    public func impact(of node: PlanNode) -> Double {
        // `totalWork` is zero for an ANALYZE run with TIMING off, which has
        // rows but no times; cost is then the best weight there is.
        hasActuals && totalWork > 0 ? timeShare(of: node) : costShare(of: node)
    }

    public var totalBuffers: BufferUsage { root.metrics.buffers }
}

// MARK: - Parsing
