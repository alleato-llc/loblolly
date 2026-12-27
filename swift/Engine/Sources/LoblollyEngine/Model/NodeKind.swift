import Foundation

/// Broad classification of a plan node, derived from its `Node Type` string.
///
/// The analyzer and the canvas both branch on this rather than on raw strings,
/// so a new spelling only has to be handled in one place.
public enum NodeKind: String, Sendable {
    case seqScan, indexScan, indexOnlyScan, bitmapHeapScan, bitmapIndexScan
    case tidScan, foreignScan, subqueryScan, functionScan, valuesScan
    case cteScan, workTableScan, namedTuplestoreScan, tableFuncScan, sampleScan
    case nestedLoop, hashJoin, mergeJoin
    case hash, materialize, memoize, sort, incrementalSort
    case aggregate, groupAggregate, hashAggregate, windowAgg, unique, setOp
    case gather, gatherMerge
    case append, mergeAppend, recursiveUnion
    case limit, result, projectSet, lockRows, modifyTable
    case other

    /// Nodes that read a physical relation. Used by the query linker and by the
    /// diagnostics that talk about tables and indexes.
    public var isScan: Bool {
        switch self {
        case .seqScan, .indexScan, .indexOnlyScan, .bitmapHeapScan,
             .bitmapIndexScan, .tidScan, .foreignScan, .sampleScan:
            return true
        default:
            return false
        }
    }

    public var isJoin: Bool {
        switch self {
        case .nestedLoop, .hashJoin, .mergeJoin: return true
        default: return false
        }
    }

    /// True when the node must consume its whole input before it can emit its
    /// first row.
    ///
    /// This decides how far a `LIMIT` reaches. A limit stops the nodes feeding
    /// it early, but only until it hits a blocking node: a `Sort` has to read
    /// every input row before it can emit the smallest one, so everything below
    /// a sort runs to completion no matter how small the limit is.
    ///
    /// The blocking node's own *output* is still capped -- a top-N sort under
    /// `LIMIT 20` emits 20 rows -- so it is the node's children, not the node
    /// itself, that stop being truncated.
    public var isBlocking: Bool {
        switch self {
        case .sort, .hash, .hashAggregate, .aggregate, .setOp:
            return true
        // Incremental sort and group aggregate emit per group, and merge joins
        // stream, so a limit above them does propagate downward. So do three
        // that sound as if they should not: Materialize stores rows as they are
        // asked for, WindowAgg reads a partition at a time (or a row at a time,
        // for the likes of row_number), and Recursive Union hands over each row
        // as it is found.
        default:
            return false
        }
    }

    /// Nodes that can hold a large working set in memory and spill when they
    /// cannot. These get the disk-spill diagnostics.
    public var canSpill: Bool {
        switch self {
        case .sort, .incrementalSort, .hash, .hashAggregate, .aggregate,
             .materialize, .memoize:
            return true
        default:
            return false
        }
    }

    public init(nodeType: String) {
        switch nodeType {
        case "Seq Scan":                self = .seqScan
        case "Index Scan":              self = .indexScan
        case "Index Only Scan":         self = .indexOnlyScan
        case "Bitmap Heap Scan":        self = .bitmapHeapScan
        case "Bitmap Index Scan":       self = .bitmapIndexScan
        case "Tid Scan", "Tid Range Scan": self = .tidScan
        case "Foreign Scan":            self = .foreignScan
        case "Subquery Scan":           self = .subqueryScan
        case "Function Scan":           self = .functionScan
        case "Values Scan":             self = .valuesScan
        case "CTE Scan":                self = .cteScan
        case "WorkTable Scan":          self = .workTableScan
        case "Named Tuplestore Scan":   self = .namedTuplestoreScan
        case "Table Function Scan":     self = .tableFuncScan
        case "Sample Scan":             self = .sampleScan
        case "Nested Loop":             self = .nestedLoop
        case "Hash Join":               self = .hashJoin
        case "Merge Join":              self = .mergeJoin
        case "Hash":                    self = .hash
        case "Materialize":             self = .materialize
        case "Memoize":                 self = .memoize
        case "Sort":                    self = .sort
        case "Incremental Sort":        self = .incrementalSort
        case "Aggregate":               self = .aggregate
        case "GroupAggregate":          self = .groupAggregate
        case "HashAggregate":           self = .hashAggregate
        case "WindowAgg":               self = .windowAgg
        case "Unique":                  self = .unique
        case "SetOp", "HashSetOp":      self = .setOp
        case "Gather":                  self = .gather
        case "Gather Merge":            self = .gatherMerge
        case "Append":                  self = .append
        case "Merge Append":            self = .mergeAppend
        case "Recursive Union":         self = .recursiveUnion
        case "Limit":                   self = .limit
        case "Result":                  self = .result
        case "ProjectSet":              self = .projectSet
        case "LockRows":                self = .lockRows
        case "ModifyTable", "Insert", "Update", "Delete", "Merge":
            self = .modifyTable
        default:
            // Aggregate reports its strategy in a separate key on some
            // releases; fall back to the generic bucket.
            self = .other
        }
    }
}
