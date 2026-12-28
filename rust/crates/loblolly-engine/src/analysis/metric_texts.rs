//! What a figure means on the node it is on. EXPLAIN has one word for different
//! things: 3 loops is three processes under a Gather and three repeats under a
//! recursive query, and the time a Limit takes says nothing at all.

use crate::format::{duration, factor, percent, rows};
use crate::model::document::ExplainDocument;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;

pub(super) fn own_time(node: &PlanNode, document: &ExplainDocument) -> String {
    let below: f64 = document
        .children(node)
        .filter_map(|child| child.metrics.inclusive_time)
        .sum();
    let below = duration(below);
    use NodeKind::*;
    match node.kind {
        Limit => format!(
            "Near zero by design. A Limit only counts rows and stops pulling; it does no work of \
             its own. Almost all of the {below} underneath it belongs to its child. Nothing about \
             this node's performance can be read from this number."
        ),
        Gather | GatherMerge => format!(
            "Near zero by design. A Gather only collects rows from parallel workers; the real work \
             is the {below} in the subtree beneath it, spread across those workers."
        ),
        Result | ProjectSet => "Near zero by design. This node just evaluates an expression per \
                                row and passes it on."
            .into(),
        Materialize | Memoize => "Time spent stashing rows so they can be replayed cheaply, \
                                  rather than producing them. Useful when the parent re-reads \
                                  this subtree many times."
            .into(),
        Sort | IncrementalSort => format!(
            "Time spent comparing and ordering rows, excluding the {below} it took to produce \
             them. A sort must consume its whole input before it can emit the first row."
        ),
        Hash => format!(
            "Time spent building the hash table from the {below} subtree beneath it. This is the \
             build side of a hash join."
        ),
        HashJoin | MergeJoin | NestedLoop => format!(
            "Join bookkeeping only -- matching rows from the two inputs. The cost of producing \
             those inputs ({below}) sits on the child nodes, not here."
        ),
        SeqScan | IndexScan | IndexOnlyScan | BitmapHeapScan | BitmapIndexScan | TidScan
        | ForeignScan | SampleScan => "Time spent reading pages and applying this node's own \
                                       filters. For a scan this is genuine work and usually the \
                                       honest place to look first."
            .into(),
        Aggregate | HashAggregate | GroupAggregate | WindowAgg => format!(
            "Time spent grouping rows and computing aggregates, excluding the {below} spent \
             producing the input."
        ),
        _ => format!(
            "Time spent in this node alone. The {below} spent in the subtree beneath it is \
             excluded, so this attributes cost to the node that actually incurred it."
        ),
    }
}

pub(super) fn share(document: &ExplainDocument) -> String {
    let parallel = if document.used_parallel_workers() {
        format!(
            " That total exceeds the {} on the clock, because parallel workers run at the same \
             time — so shares are of work done rather than of elapsed time.",
            duration(document.total_time())
        )
    } else {
        String::new()
    };
    format!(
        "This node's own time as a fraction of every node's own time added together ({}).{parallel} \
         Shares across the whole plan add up to 100%.",
        duration(document.total_work)
    )
}

/// The figure most often misread.
pub(super) fn loops(node: &PlanNode, document: &ExplainDocument) -> String {
    let count = node.metrics.actual_loops;
    let loops = rows(count);
    let processes = document.processes_by_node.get(&node.id);
    if document.loops_count_processes(node) {
        let workers = count as i64 - 1;
        let plural = if workers == 1 { "" } else { "s" };
        return format!(
            "This did not run {loops} times over. It ran once in each of {loops} processes — \
             {workers} parallel worker{plural} plus the leader — at the same time. Row counts and \
             timings shown for this node are the average per process, so multiply by {loops} for \
             the totals that reached the parent."
        );
    }
    if let Some(processes) = processes {
        return format!(
            "Re-run {loops} times in total, spread over {processes} parallel processes: typically \
             the inner side of a join, run once for every row its process got from the outer side. \
             Row counts and timings are per execution."
        );
    }
    match node.parent_relationship.as_deref() {
        Some("Inner") => format!(
            "The inner side of a join, re-run {loops} times: once for every row arriving from the \
             outer side. This multiplier is what makes a nested loop expensive when the outer row \
             count is larger than the planner expected. Row counts and timings are per execution."
        ),
        Some("InitPlan" | "SubPlan") => format!(
            "A subplan, evaluated {loops} times — typically once per row of the query that \
             references it. Figures shown are per execution."
        ),
        _ => format!(
            "This node genuinely ran {loops} separate times, for instance once per level of a \
             recursive query. Row counts and timings are the average of a single execution, not \
             the total."
        ),
    }
}

pub(super) fn rows_produced(node: &PlanNode, document: &ExplainDocument) -> String {
    let metrics = &node.metrics;
    let (loops, total) = (rows(metrics.actual_loops), rows(metrics.total_actual_rows));
    let mut text = if metrics.actual_loops <= 1.0 {
        "How many rows this node actually emitted to its parent.".to_string()
    } else if document.loops_count_processes(node) {
        format!(
            "The average number of rows produced by each of the {loops} parallel processes, not \
             the total. Across all of them {total} rows reached the parent."
        )
    } else {
        format!("The average per execution, across {loops} runs — {total} rows in total.")
    };
    if document.truncated_by_limit.contains(&node.id) {
        text += " A LIMIT above stopped this node early, so this is what was consumed rather than \
                 what it could have produced.";
    }
    text
}

pub(super) fn rows_in_all(node: &PlanNode, document: &ExplainDocument) -> String {
    let loops = rows(node.metrics.actual_loops);
    if document.loops_count_processes(node) {
        format!(
            "Every row this node produced, summed over the {loops} processes that ran it. This is \
             the figure that actually flowed to the parent."
        )
    } else {
        format!("Every row this node produced across all {loops} executions.")
    }
}

/// Always both numbers, so that the verdict can be checked.
pub(super) fn estimate(node: &PlanNode, document: &ExplainDocument) -> String {
    let metrics = &node.metrics;
    let both = format!(
        "Predicted {}, actual {}",
        rows(metrics.plan_rows),
        rows(metrics.actual_rows)
    );
    let off = metrics.estimation_factor.unwrap_or(1.0);
    let rest = if !document.estimate_error_is_genuine(node) {
        " — but this node produced fewer rows only because a LIMIT above it stopped reading early, \
         so the gap says nothing about the planner. Nodes below a blocking node such as a Sort are \
         judged normally, since those run to completion regardless of the limit."
    } else if off < 1.05 {
        ". The planner got this right, so the join order, join strategy and memory sizing it chose \
         above this node rest on sound information."
    } else if off < 1.1 {
        " — close enough that it would not have changed any of the planner's choices."
    } else if metrics.estimate_was_low {
        ". Under-estimates are the dangerous direction: they lead the planner to pick nested loops \
         over hash joins and to size hash tables too small, so the damage shows up in the nodes \
         above this one rather than here."
    } else {
        ". Over-estimates are usually milder than under-estimates, but can still cause needless \
         sorts and over-sized hash tables."
    };
    both + rest
}

pub(super) fn hash_batches(batches: i64, original: i64) -> String {
    if batches <= 1 {
        "The hash table fit in work_mem in a single pass.".into()
    } else if original < batches {
        format!(
            "The hash table outgrew work_mem during execution and was re-partitioned from \
             {original} into {batches} batches on the fly. That rebuild is wasted work, and it \
             means the planner's row estimate for the build side was too low."
        )
    } else {
        format!(
            "The hash table did not fit in work_mem, so it was split into {batches} batches \
             written to and read back from disk."
        )
    }
}

pub(super) fn discarded(read: f64, ratio: f64) -> String {
    format!(
        "This node read {} rows and threw away {} of them. Work spent here is wasted -- an index \
         on the filtered column would let Postgres skip these rows instead of reading and \
         rejecting them.",
        rows(read),
        percent(ratio)
    )
}

pub(super) fn workers(planned: i64, launched: Option<i64>) -> String {
    let Some(launched) = launched else {
        let plural = if planned == 1 { "" } else { "s" };
        return format!(
            "The planner costed this for {planned} worker{plural} alongside the leader. How many \
             would really start is only known by running it with ANALYZE."
        );
    };
    if launched < planned {
        return format!(
            "The plan was costed assuming {planned} workers but only {launched} started, usually \
             because other sessions were using the worker pool. The real cost is therefore higher \
             than the planner assumed."
        );
    }
    let plural = if launched == 1 { "" } else { "es" };
    format!(
        "{launched} worker process{plural} ran alongside the leader. Together they share the rows, \
         so each handles roughly 1 in {} of them.",
        planned + 1
    )
}

pub(super) fn off_by(factor_off: f64, was_low: bool) -> String {
    format!(
        "{} too {}",
        factor(factor_off),
        if was_low { "low" } else { "high" }
    )
}
