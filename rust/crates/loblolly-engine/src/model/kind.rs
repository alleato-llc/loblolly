/// Broad classification of a plan node, from its `Node Type`.
///
/// Rules branch on this rather than on raw strings, so a new spelling is handled
/// in one place.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum NodeKind {
    SeqScan,
    IndexScan,
    IndexOnlyScan,
    BitmapHeapScan,
    BitmapIndexScan,
    TidScan,
    ForeignScan,
    SubqueryScan,
    FunctionScan,
    ValuesScan,
    CteScan,
    WorkTableScan,
    NamedTuplestoreScan,
    TableFuncScan,
    SampleScan,
    NestedLoop,
    HashJoin,
    MergeJoin,
    Hash,
    Materialize,
    Memoize,
    Sort,
    IncrementalSort,
    Aggregate,
    GroupAggregate,
    HashAggregate,
    WindowAgg,
    Unique,
    SetOp,
    Gather,
    GatherMerge,
    Append,
    MergeAppend,
    RecursiveUnion,
    Limit,
    Result,
    ProjectSet,
    LockRows,
    ModifyTable,
    Other,
}

impl NodeKind {
    /// `strategy` tells apart the three things JSON output calls "Aggregate".
    pub fn new(node_type: &str, strategy: Option<&str>) -> Self {
        match node_type {
            "Seq Scan" => Self::SeqScan,
            "Index Scan" => Self::IndexScan,
            "Index Only Scan" => Self::IndexOnlyScan,
            "Bitmap Heap Scan" => Self::BitmapHeapScan,
            "Bitmap Index Scan" => Self::BitmapIndexScan,
            "Tid Scan" | "Tid Range Scan" => Self::TidScan,
            "Foreign Scan" => Self::ForeignScan,
            "Subquery Scan" => Self::SubqueryScan,
            "Function Scan" => Self::FunctionScan,
            "Values Scan" => Self::ValuesScan,
            "CTE Scan" => Self::CteScan,
            "WorkTable Scan" => Self::WorkTableScan,
            "Named Tuplestore Scan" => Self::NamedTuplestoreScan,
            "Table Function Scan" => Self::TableFuncScan,
            "Sample Scan" => Self::SampleScan,
            "Nested Loop" => Self::NestedLoop,
            "Hash Join" => Self::HashJoin,
            "Merge Join" => Self::MergeJoin,
            "Hash" => Self::Hash,
            "Materialize" => Self::Materialize,
            "Memoize" => Self::Memoize,
            "Sort" => Self::Sort,
            "Incremental Sort" => Self::IncrementalSort,
            "Aggregate" => match strategy {
                Some("Hashed") => Self::HashAggregate,
                Some("Sorted") => Self::GroupAggregate,
                _ => Self::Aggregate,
            },
            "GroupAggregate" => Self::GroupAggregate,
            "HashAggregate" => Self::HashAggregate,
            "WindowAgg" => Self::WindowAgg,
            "Unique" => Self::Unique,
            "SetOp" | "HashSetOp" => Self::SetOp,
            "Gather" => Self::Gather,
            "Gather Merge" => Self::GatherMerge,
            "Append" => Self::Append,
            "Merge Append" => Self::MergeAppend,
            "Recursive Union" => Self::RecursiveUnion,
            "Limit" => Self::Limit,
            "Result" => Self::Result,
            "ProjectSet" => Self::ProjectSet,
            "LockRows" => Self::LockRows,
            "ModifyTable" | "Insert" | "Update" | "Delete" | "Merge" => Self::ModifyTable,
            _ => Self::Other,
        }
    }

    /// Reads a table or an index.
    pub fn is_scan(self) -> bool {
        matches!(
            self,
            Self::SeqScan
                | Self::IndexScan
                | Self::IndexOnlyScan
                | Self::BitmapHeapScan
                | Self::BitmapIndexScan
                | Self::TidScan
                | Self::ForeignScan
                | Self::SampleScan
        )
    }

    pub fn is_join(self) -> bool {
        matches!(self, Self::NestedLoop | Self::HashJoin | Self::MergeJoin)
    }

    pub fn is_gather(self) -> bool {
        matches!(self, Self::Gather | Self::GatherMerge)
    }

    /// Has to consume its whole input before it returns a row, which is what
    /// stops a `LIMIT` above it reaching any further down.
    ///
    /// Incremental sort, group aggregate and merge join stream. So do three that
    /// sound as if they should not: Materialize stores rows as they are asked
    /// for, WindowAgg reads no further than its frame, and Recursive Union hands
    /// over each row as it finds it.
    pub fn is_blocking(self) -> bool {
        matches!(
            self,
            Self::Sort | Self::Hash | Self::HashAggregate | Self::Aggregate | Self::SetOp
        )
    }
}
