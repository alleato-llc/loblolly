use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;

/// What a node does, for somebody who has never met one.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NodeExplanation {
    pub what_it_is: String,
    pub why_chosen: String,
    pub what_to_watch: String,
}

/// Explains a node, taking its parallel and join variants into account.
pub fn explain(node: &PlanNode) -> NodeExplanation {
    let [what, why, watch] = texts(node.kind).map(str::to_string);
    let mut guide = NodeExplanation {
        what_it_is: what,
        why_chosen: why,
        what_to_watch: watch,
    };
    if node.parallel_aware {
        guide.what_it_is += " Several worker processes run this at the same time, each handling \
                             part of the data.";
        guide.why_chosen += " Postgres parallelised it because the estimated cost was high enough \
                             to be worth the overhead of starting workers.";
        guide.what_to_watch += " Because workers run concurrently, the row counts and timings \
                                shown here are per-worker averages, not totals.";
    }
    if let Some(join) = node.join_type.as_deref() {
        if node.kind.is_join() && join != "Inner" {
            guide.what_it_is += " ";
            guide.what_it_is += &join_meaning(join);
        }
    }
    guide
}

/// What a join does with rows that match nothing. The first input is the upper of
/// the two in EXPLAIN's text output.
fn join_meaning(join: &str) -> String {
    match join {
        "Left" => {
            "As a left join, it keeps rows from its first input even when nothing in the second \
             matches."
        }
        "Right" => {
            "As a right join, it keeps rows from its second input even when nothing in the first \
             matches. Postgres often turns a LEFT JOIN around like this to build the smaller side."
        }
        "Full" => "As a full join, it keeps unmatched rows from both inputs.",
        "Semi" => {
            "As a semi join, it emits each row of its first input at most once, if anything in the \
             second matches. This is how EXISTS and IN run."
        }
        "Anti" => {
            "As an anti join, it emits only the rows of its first input that match nothing in the \
             second. This is how NOT EXISTS runs."
        }
        "Right Semi" => {
            "As a right semi join, it emits each row of its second input at most once, if anything \
             in the first matches."
        }
        "Right Anti" => {
            "As a right anti join, it emits only the rows of its second input that match nothing \
             in the first."
        }
        other => return format!("Its join type is {other}."),
    }
    .into()
}

/// What it is, why the planner picks it, and what makes it a problem.
fn texts(kind: NodeKind) -> [&'static str; 3] {
    match kind {
        NodeKind::SeqScan => [
            "Reads every row in the table, start to finish, and throws away the ones that do not \
             match.",
            "There was no usable index, or Postgres expected to need a large fraction of the rows \
             anyway. Reading a table straight through is far cheaper per row than jumping around \
             an index.",
            "A selective filter. If most of what it reads is immediately discarded, an index on \
             the filtered column would let Postgres skip those rows instead of reading and \
             rejecting them.",
        ],
        NodeKind::IndexScan => [
            "Walks an index to find matching entries, then fetches each matching row from the \
             table itself.",
            "The condition was selective enough that visiting a handful of rows beats reading the \
             whole table.",
            "A high row count. Every match costs a separate jump into the table, so an index scan \
             returning a large share of the table is slower than simply scanning it.",
        ],
        NodeKind::IndexOnlyScan => [
            "Answers entirely from the index, never touching the table, because the index already \
             contains every column the query asked for.",
            "The index covers the query. This is the cheapest way Postgres can read data.",
            "Heap Fetches above zero. That means the visibility map was stale and the scan had to \
             visit the table after all, undoing the benefit. VACUUM refreshes the map.",
        ],
        NodeKind::BitmapIndexScan => [
            "Scans an index and builds a bitmap of which table pages hold matching rows, rather \
             than fetching rows one at a time.",
            "The condition matched too many rows for a plain index scan but too few to justify \
             reading everything. It also lets several indexes be combined for one query.",
            "Nothing on its own -- it is always paired with a Bitmap Heap Scan, which is where \
             the cost shows up.",
        ],
        NodeKind::BitmapHeapScan => [
            "Reads the table pages that a Bitmap Index Scan identified, visiting them in physical \
             order.",
            "Sorting the pages before reading turns scattered random I/O into a mostly sequential \
             sweep, which disks and the OS handle far better.",
            "Rows Removed by Index Recheck. If the bitmap outgrew work_mem it degrades to page \
             granularity, and every row on a matching page has to be re-tested.",
        ],
        NodeKind::TidScan => [
            "Fetches rows directly by their physical location in the table.",
            "The query referenced ctid explicitly, or a WHERE CURRENT OF clause pinned specific \
             rows.",
            "Nothing usually -- this is about as direct as a read gets.",
        ],
        NodeKind::ForeignScan => [
            "Reads rows from another server through a foreign data wrapper.",
            "The table lives outside this database.",
            "How much work was pushed to the remote side. If filtering happens locally, every row \
             crosses the network before being discarded.",
        ],
        NodeKind::SampleScan => [
            "Reads a statistical sample of the table rather than all of it.",
            "The query used TABLESAMPLE.",
            "Nothing -- results are approximate by construction.",
        ],
        NodeKind::SubqueryScan => [
            "Passes rows up from a subquery that could not be flattened into the outer query.",
            "The subquery had something -- a LIMIT, a DISTINCT, a volatile function -- that \
             stopped Postgres merging it into the parent.",
            "Its own cost is trivial; the subtree beneath it is what matters.",
        ],
        NodeKind::FunctionScan => [
            "Treats the rows returned by a set-returning function as a table.",
            "The query selected FROM a function.",
            "Row estimates. Postgres has no statistics for a function's output and falls back to \
             a fixed guess, which can be wildly wrong.",
        ],
        NodeKind::TableFuncScan => [
            "Produces rows from a table function such as XMLTABLE or JSON_TABLE.",
            "The query used one of those constructs.",
            "Row estimates, for the same reason as a Function Scan.",
        ],
        NodeKind::ValuesScan => [
            "Produces the literal rows of a VALUES list.",
            "The query included an inline list of rows.",
            "Nothing -- the row count is exact and known.",
        ],
        NodeKind::CteScan => [
            "Reads the already-computed result of a WITH clause.",
            "The CTE was materialised rather than inlined -- because it is recursive, marked \
             MATERIALIZED, or referenced more than once.",
            "Repeated scans of an expensive CTE. The CTE is computed once, but if the result is \
             large, reading it back repeatedly still costs.",
        ],
        NodeKind::WorkTableScan => [
            "Reads the rows produced by the previous iteration of a recursive query.",
            "It is the mechanism a Recursive Union uses to feed each round into the next.",
            "Its loop count, which tells you how many levels the recursion went.",
        ],
        NodeKind::NamedTuplestoreScan => [
            "Reads a stored set of rows, such as a trigger's transition table.",
            "A trigger or similar construct made a row set available by name.",
            "Its row count, which is however many rows the statement touched.",
        ],
        NodeKind::NestedLoop => [
            "For every row from the outer side, scans the inner side looking for matches.",
            "The outer side was expected to be small, or the inner side has an index that makes \
             each lookup nearly free.",
            "The inner side's execution count. Total cost is outer rows multiplied by inner cost, \
             so an under-estimated outer row count turns this into the slowest thing in the plan.",
        ],
        NodeKind::HashJoin => [
            "Builds a hash table from one side of the join, then probes it once with every row \
             from the other side.",
            "An equality join where the smaller side was expected to fit in work_mem. Usually the \
             fastest option for joining two large inputs.",
            "Hash Batches above 1. That means the build side did not fit in memory and had to be \
             split into batches written out to disk.",
        ],
        NodeKind::MergeJoin => [
            "Walks two inputs that are already sorted on the join key, advancing through both in \
             step and matching as it goes.",
            "Both sides were already sorted, or sorting them was cheaper than building a hash \
             table.",
            "The Sorts feeding it. The merge itself is cheap; the sorts below it often are not.",
        ],
        NodeKind::Hash => [
            "Builds the in-memory hash table that a Hash Join probes.",
            "It always sits directly under a Hash Join -- it is that join's build side.",
            "Peak memory against work_mem, and the batch count. Both tell you whether the hash \
             table fitted.",
        ],
        NodeKind::Sort => [
            "Puts rows in order. It must read its entire input before it can emit even the first \
             row.",
            "An ORDER BY asked for it, or a merge join or grouped aggregate above needs sorted \
             input.",
            "The sort method. \"external merge\" means it spilled to disk and work_mem was too \
             small; \"top-N heapsort\" means a LIMIT let it keep only the rows it actually \
             needed.",
        ],
        NodeKind::IncrementalSort => [
            "Sorts in small groups, taking advantage of input that is already sorted on some of \
             the requested columns.",
            "The input was partly sorted -- often by an index -- so only the remaining columns \
             needed ordering.",
            "Nothing usually. This is strictly better than a full sort, and unlike one it can \
             start emitting rows early.",
        ],
        NodeKind::Aggregate => [
            "Reduces its whole input to a single row -- a count, a sum, a maximum.",
            "The query aggregated without a GROUP BY.",
            "Nothing on the aggregate itself; the cost is in producing its input.",
        ],
        NodeKind::HashAggregate => [
            "Groups rows using an in-memory hash table keyed by the GROUP BY columns.",
            "Grouping was needed and the number of distinct groups was expected to fit in \
             work_mem. No sorting required, so usually the faster grouping strategy.",
            "Disk spilling. If there turn out to be far more groups than estimated, it spills, \
             and the cause is a bad distinct-value estimate.",
        ],
        NodeKind::GroupAggregate => [
            "Groups rows arriving in sorted order, closing off each group as the key changes.",
            "The input was already sorted, or there were too many distinct groups to hash safely.",
            "The Sort below it, which is usually where the real cost is.",
        ],
        NodeKind::WindowAgg => [
            "Evaluates window functions -- running totals, rankings, lag and lead -- over ordered \
             partitions of rows.",
            "The query used an OVER clause.",
            "The sort feeding it, and memory use on large partitions.",
        ],
        NodeKind::Unique => [
            "Removes adjacent duplicate rows from sorted input.",
            "A DISTINCT or UNION needed de-duplication and the input was already ordered.",
            "The sort below it.",
        ],
        NodeKind::SetOp => [
            "Computes INTERSECT or EXCEPT between two inputs.",
            "The query used one of those set operators.",
            "Both inputs are read in full, so the cost is whatever produces them.",
        ],
        NodeKind::Gather => [
            "Collects rows from parallel worker processes and passes them up to the leader, in \
             whatever order they arrive.",
            "It sits at the top of every parallel section of a plan -- it is the boundary where \
             parallel execution ends.",
            "Workers Launched below Workers Planned, which means the plan was costed for more \
             parallelism than it got. Also remember that everything below this node reports \
             per-worker averages.",
        ],
        NodeKind::GatherMerge => [
            "Collects rows from parallel workers while preserving their sort order.",
            "Same as a Gather, but the query needed ordered output, so each worker sorted its \
             share and this merges the streams.",
            "The same worker shortfall as a Gather. It is slightly more expensive because order \
             has to be maintained.",
        ],
        NodeKind::Append => [
            "Runs several child plans one after another and concatenates their rows.",
            "The query read a partitioned table, an inheritance tree, or a UNION ALL.",
            "How many children there are. If a partitioned table shows every partition here, \
             partition pruning did not happen and the query is reading far more than it needs.",
        ],
        NodeKind::MergeAppend => [
            "Concatenates several already-sorted children while keeping the overall order.",
            "Same as an Append, but ordered output was required.",
            "The same pruning question as an Append.",
        ],
        NodeKind::RecursiveUnion => [
            "Runs a recursive CTE: evaluates the base term once, then repeats the recursive term \
             until it produces no new rows.",
            "The query used WITH RECURSIVE.",
            "The iteration count. Each round re-runs the whole recursive branch, so deep \
             recursion multiplies its cost.",
        ],
        NodeKind::Limit => [
            "Stops asking for rows once enough have been produced.",
            "The query had a LIMIT, OFFSET or FETCH FIRST.",
            "Its own time is near zero by design -- a Limit does no work itself. Its real effect \
             is on the nodes below, which may stop early. Note that a blocking node such as a \
             Sort still has to read everything regardless.",
        ],
        NodeKind::Materialize => [
            "Stores its input so the parent can read it repeatedly without re-running the subtree \
             beneath.",
            "The parent -- usually a nested loop -- needs to scan this side more than once, and \
             caching it is cheaper than recomputing.",
            "Memory use when the stored set is large.",
        ],
        NodeKind::Memoize => [
            "Caches results from the inner side of a join, keyed by the lookup parameters, so \
             repeated lookups are answered from memory.",
            "The inner side is looked up many times with a small number of distinct keys.",
            "The hit ratio. A low one means the cache costs more to maintain than it saves, \
             usually because distinct-value estimates were wrong.",
        ],
        NodeKind::Result => [
            "Evaluates an expression and emits the resulting row, or applies a one-time \
             condition.",
            "The query needed a computed row with no table behind it, or a condition that can be \
             decided once instead of per row.",
            "A one-time filter that is false: the whole subtree beneath is then skipped entirely.",
        ],
        NodeKind::ProjectSet => [
            "Expands set-returning functions in the SELECT list into multiple output rows.",
            "The select list called something like unnest or generate_series.",
            "Row multiplication -- each input row can become many.",
        ],
        NodeKind::LockRows => [
            "Takes row-level locks on the rows it passes through.",
            "The query used SELECT FOR UPDATE or FOR SHARE.",
            "Contention. Under concurrency this node is where sessions wait for each other.",
        ],
        NodeKind::ModifyTable => [
            "Performs the actual INSERT, UPDATE, DELETE or MERGE.",
            "It is the top of any data-modifying statement.",
            "Trigger time and index maintenance, neither of which appears in the plan tree. A \
             slow write with a cheap-looking plan usually means triggers or foreign keys.",
        ],
        NodeKind::Other => [
            "A node type this version of the app does not have a description for.",
            "Postgres has many specialised node types, and new ones arrive with each release.",
            "The metrics below still apply, and the raw fields section shows everything Postgres \
             reported.",
        ],
    }
}
