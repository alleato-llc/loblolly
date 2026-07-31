import Foundation

/// Every number the app puts in front of a person.
///
/// Grouped by the phase of query processing it comes from, because that is the
/// distinction that makes a plan readable: the planner *predicts*, the executor
/// *measures*, and the gap between the two is what makes plans go wrong.
public enum MetricKind: String, CaseIterable, Sendable {
    // Predicted -- decided before a single row was read.
    case estimatedRows, estimatedCost, rowWidth

    // Measured -- what the executor actually did.
    case selfTime, totalTime, shareOfWork, rowsProduced, timesExecuted, totalRows

    // Accuracy -- predicted versus measured.
    case estimateError

    // Memory -- interactions with work_mem.
    case sortMethod, sortSpace, hashBatches, peakMemory

    // Data access.
    case sharedHit, sharedRead, sharedDirtied, sharedWritten
    case tempBlocks, ioReadTime, heapFetches, rowsRemovedByFilter

    // Parallelism.
    case workers

    /// The EXPLAIN JSON keys this metric renders.
    ///
    /// Exists so the inspector's raw-field dump can exclude what it already
    /// shows without a view maintaining its own copy of the list. Adding a
    /// metric here is enough to keep both in step.
    public var sourceKeys: [String] {
        switch self {
        case .estimatedRows:       return ["Plan Rows"]
        case .estimatedCost:       return ["Startup Cost", "Total Cost"]
        case .rowWidth:            return ["Plan Width"]
        case .selfTime, .totalTime:
            return ["Actual Total Time", "Actual Startup Time"]
        case .shareOfWork:         return []
        case .rowsProduced:        return ["Actual Rows"]
        case .timesExecuted, .totalRows:
            return ["Actual Loops"]
        case .estimateError:       return []
        case .sortMethod:          return ["Sort Method"]
        case .sortSpace:           return ["Sort Space Used", "Sort Space Type"]
        case .hashBatches:
            return ["Hash Batches", "Original Hash Batches", "Hash Buckets",
                    "Original Hash Buckets"]
        case .peakMemory:          return ["Peak Memory Usage"]
        case .sharedHit:           return ["Shared Hit Blocks"]
        case .sharedRead:          return ["Shared Read Blocks"]
        case .sharedDirtied:       return ["Shared Dirtied Blocks"]
        case .sharedWritten:       return ["Shared Written Blocks"]
        case .tempBlocks:          return ["Temp Read Blocks", "Temp Written Blocks"]
        case .ioReadTime:
            return ["I/O Read Time", "Shared I/O Read Time"]
        case .heapFetches:         return ["Heap Fetches"]
        case .rowsRemovedByFilter: return ["Rows Removed by Filter"]
        case .workers:             return ["Workers Planned", "Workers Launched"]
        }
    }

    /// Which section of the inspector this belongs in.
    public var group: MetricGroup {
        switch self {
        case .estimatedRows, .estimatedCost, .rowWidth:
            return .predicted
        case .selfTime, .totalTime, .shareOfWork, .rowsProduced, .timesExecuted, .totalRows:
            return .measured
        case .estimateError:
            return .accuracy
        case .sortMethod, .sortSpace, .hashBatches, .peakMemory:
            return .memory
        case .sharedHit, .sharedRead, .sharedDirtied, .sharedWritten, .tempBlocks,
             .ioReadTime, .heapFetches, .rowsRemovedByFilter:
            return .dataAccess
        case .workers:
            return .parallelism
        }
    }
}

public enum MetricGroup: String, CaseIterable, Sendable {
    case predicted   = "What the planner predicted"
    case measured    = "What actually happened"
    case accuracy    = "Was the prediction right?"
    case memory      = "Memory and spilling"
    case dataAccess  = "Data access"
    case parallelism = "Parallelism"

    /// Ordering in the inspector, following the life of a query.
    public var order: Int {
        switch self {
        case .predicted:   return 0
        case .measured:    return 1
        case .accuracy:    return 2
        case .memory:      return 3
        case .dataAccess:  return 4
        case .parallelism: return 5
        }
    }
}
