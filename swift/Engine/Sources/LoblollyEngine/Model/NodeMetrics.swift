import Foundation

/// Derived per-node numbers. Everything the UI and the diagnostics need is
/// precomputed here so neither has to re-walk the tree.
public struct NodeMetrics: Sendable, Hashable {
    /// Time for one iteration of this node, in milliseconds, as reported.
    public var actualTotalTime: Double?
    public var actualStartupTime: Double?
    public var actualLoops: Double = 1

    /// `actualTotalTime * actualLoops` -- the node's whole contribution
    /// including everything beneath it.
    public var inclusiveTime: Double?

    /// Inclusive time minus the inclusive time of all children: the cost of
    /// this node's own work. This is the number worth ranking nodes by.
    public var exclusiveTime: Double?

    public var planRows: Double = 0
    /// Rows produced by a single iteration.
    public var actualRows: Double?
    /// `actualRows * actualLoops` -- total rows this node emitted.
    public var totalActualRows: Double?
    public var planWidth: Int = 0

    public var startupCost: Double = 0
    public var totalCost: Double = 0
    public var exclusiveCost: Double = 0

    public var buffers = BufferUsage()
    public var exclusiveBuffers = BufferUsage()
    /// Time blocked on reads, including beneath this node, as reported.
    public var ioReadTime: Double?
    /// The part of `ioReadTime` that is this node's own.
    public var exclusiveIOReadTime: Double?
    public var ioWriteTime: Double?

    public var workersPlanned: Int?
    public var workersLaunched: Int?

    public var rowsRemovedByFilter: Double?
    public var rowsRemovedByJoinFilter: Double?
    public var rowsRemovedByIndexRecheck: Double?
    public var heapFetches: Double?

    public var sortMethod: String?
    public var sortSpaceUsedKB: Double?
    public var sortSpaceType: String?

    public var hashBatches: Int?
    public var originalHashBatches: Int?
    public var hashBuckets: Int?
    public var peakMemoryUsageKB: Double?

    /// How far the planner's row estimate was from reality, always >= 1.
    /// `nil` when there is nothing to compare: no ANALYZE, COSTS off, a node
    /// that never ran, or one Postgres does not count rows for.
    public var estimationFactor: Double?
    /// True when the planner predicted *fewer* rows than actually appeared.
    /// Underestimates are the dangerous direction: they lead to nested loops
    /// and undersized hashes.
    public var estimateWasLow: Bool = false

    public var hasTiming: Bool { inclusiveTime != nil }

    /// Whether the executor ever reached this node.
    public var wasExecuted: Bool { actualLoops > 0 }

    /// Scales a per-iteration count up to every iteration.
    ///
    /// Most of EXPLAIN's row counts are averages over loops, and thresholds and
    /// prose about how much was read need the total. `Heap Fetches` and buffer
    /// counts are already totals and must not go through this.
    public func acrossLoops(_ perLoop: Double?) -> Double? {
        perLoop.map { $0 * actualLoops }
    }
}
