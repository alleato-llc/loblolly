//! Rules about work done, and work that need not have been.
//!
//! Row counts are totals across loops. EXPLAIN reports averages, and comparing
//! an average misses exactly the node that is expensive because it ran often.

use super::diagnostic::{Diagnostic, RuleId, Severity};
use super::index_advice::{candidate, quoted};
use super::rule_settings::RuleLimit;
use crate::format::{duration, factor, percent, rows};
use crate::model::document::ExplainDocument;
use crate::model::json;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;

pub fn findings(node: &PlanNode, document: &ExplainDocument) -> Vec<Diagnostic> {
    [
        hotspot(node, document),
        misestimate(node, document),
        sequential_scan(node, document),
        growing_scan(node, document),
        filter_discard(node, document),
        join_filter_discard(node, document),
        nested_loop(node, document),
    ]
    .into_iter()
    .flatten()
    .collect()
}

fn hotspot(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let severity = document.hotspot_severity(node)?;
    let share = percent(document.time_share(node));
    // Without this, a reader who sees the work exceed the clock assumes a bug.
    let clock = document.total_time();
    let note = if document.used_parallel_workers() && document.total_work > clock.unwrap_or(0.0) {
        format!(
            " The total is more than the {} on the clock, because parallel workers do their work \
             concurrently.",
            duration(clock)
        )
    } else {
        String::new()
    };
    Some(Diagnostic::new(
        RuleId::Hotspot,
        severity,
        format!("{} is {share} of the plan's work", node.label()),
        format!(
            "This node spent {} on its own work, out of {} across the whole plan.{note}",
            duration(node.metrics.exclusive_time),
            duration(document.total_work)
        ),
    ))
}

fn misestimate(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let severity = document.estimate_severity(node)?;
    let metrics = &node.metrics;
    let direction = if metrics.estimate_was_low {
        "low"
    } else {
        "high"
    };
    let advice = if let Some(function) = guessing_function(node, document) {
        // Its rows come from no table, so ANALYZE has nothing to learn them from.
        function_advice(function)
    } else if metrics.estimate_was_low {
        "Underestimates push the planner toward nested loops and undersized hashes. Run \
             ANALYZE on the underlying tables; if the columns are correlated, add CREATE \
             STATISTICS."
            .into()
    } else {
        "Overestimates can cause needless sorts and hash joins. Run ANALYZE on the underlying \
             tables."
            .into()
    };
    Some(
        Diagnostic::new(
            RuleId::RowMisestimate,
            severity,
            format!(
                "{} row estimate is {} too {direction}",
                node.label(),
                factor(metrics.estimation_factor?)
            ),
            format!(
                "Planner expected {} rows per loop but got {}.",
                rows(metrics.plan_rows),
                rows(metrics.actual_rows)
            ),
        )
        .advise(advice),
    )
}

/// The function an estimate comes from, when no table has a part in it.
fn guessing_function<'a>(node: &PlanNode, document: &'a ExplainDocument) -> Option<&'a PlanNode> {
    let below = document.subtree(node);
    if below.iter().any(|n| n.relation_name.is_some()) {
        return None;
    }
    below.iter().find(|n| n.kind == NodeKind::FunctionScan)
}

fn function_advice(node: &PlanNode) -> String {
    let advice = "The planner does not look inside a function. It goes by the ROWS the function \
                  declares, 1,000 unless it says otherwise, so ANALYZE cannot help.";
    let Some(name) = node.function_name.as_deref() else {
        return advice.into();
    };
    // One that comes with Postgres is not anybody's to alter.
    if node.schema_name.as_deref() == Some("pg_catalog") {
        return advice.into();
    }
    let name = match node.schema_name.as_deref() {
        Some(schema) if schema != "public" => format!("{}.{}", quoted(schema), quoted(name)),
        _ => quoted(name),
    };
    let rows = node.metrics.actual_rows.unwrap_or(1.0).max(1.0);
    format!("{advice} Declare what is usual: ALTER FUNCTION {name} ROWS {rows:.0};")
}

/// Rows a scan read and rows it threw away, in all its runs.
fn read_and_removed(node: &PlanNode) -> (f64, f64) {
    let metrics = &node.metrics;
    let returned = metrics.total_actual_rows.unwrap_or(metrics.plan_rows);
    let removed = metrics
        .across_loops(metrics.rows_removed_by_filter)
        .unwrap_or(0.0);
    (returned + removed, removed)
}

/// Whether a scan is large enough for `sequentialScan` to speak of, whether or not
/// that rule is on.
fn is_large_scan(node: &PlanNode, document: &ExplainDocument) -> bool {
    let (examined, removed) = read_and_removed(node);
    examined >= document.rules.limit(RuleLimit::SeqScanRows)
        && removed / examined >= document.rules.limit(RuleLimit::SeqScanDiscarded)
}

/// A scan that costs nothing yet. Its time and size say all is well, and only how
/// much of the table it throws away says that it will not stay so.
fn growing_scan(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    if node.kind != NodeKind::SeqScan || !node.metrics.was_executed() {
        return None;
    }
    let (examined, removed) = read_and_removed(node);
    let runs = if document.loops_count_processes(node) {
        1.0
    } else {
        node.metrics.actual_loops.max(1.0)
    };
    if examined / runs < document.rules.limit(RuleLimit::GrowingScanRows)
        || removed / examined < document.rules.limit(RuleLimit::GrowingScanDiscarded)
        || is_large_scan(node, document)
    {
        return None;
    }
    let filter = json::get_text(&node.raw, "Filter")
        .map(|filter| format!(" Filter: {filter}"))
        .unwrap_or_default();
    Some(
        Diagnostic::new(
            RuleId::GrowingScan,
            Severity::Low,
            format!(
                "Sequential scan on {} reads {} rows to return {}",
                node.qualified_relation().as_deref().unwrap_or("table"),
                rows(examined),
                rows(examined - removed)
            ),
            format!(
                "It is quick while the table is small. It reads all of it to find a few rows, \
                 though, so it takes longer with every row added.{filter}"
            ),
        )
        .advise("An index on the filtered column(s) would keep it quick.")
        .index(candidate(node, document)),
    )
}

fn sequential_scan(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    if node.kind != NodeKind::SeqScan || !is_large_scan(node, document) {
        return None;
    }
    let metrics = &node.metrics;
    let (examined, removed) = read_and_removed(node);
    let returned = examined - removed;
    // Say why more rows were read than the table holds. A parallel-aware scan
    // shares one pass between processes, so for that one it is not so.
    let loops = metrics.actual_loops;
    let times = if loops <= 1.0 {
        String::new()
    } else if !document.loops_count_processes(node) {
        format!(", over {} runs", rows(loops))
    } else if !node.parallel_aware {
        format!(
            ", because each of {} processes scanned the whole table",
            rows(loops)
        )
    } else {
        String::new()
    };
    let filter = json::get_text(&node.raw, "Filter")
        .map(|filter| format!(" Filter: {filter}"))
        .unwrap_or_default();
    Some(
        Diagnostic::new(
            RuleId::SequentialScan,
            if examined >= 500_000.0 {
                Severity::High
            } else {
                Severity::Moderate
            },
            format!(
                "Sequential scan on {} discards {} of rows",
                node.qualified_relation().as_deref().unwrap_or("table"),
                percent(removed / examined)
            ),
            format!(
                "Read {} rows and returned {}{times}.{filter}",
                rows(examined),
                rows(returned)
            ),
        )
        .advise(
            "An index on the filtered column(s) would let Postgres skip the rows it is currently \
             reading and throwing away.",
        )
        .index(candidate(node, document)),
    )
}

fn filter_discard(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let removed = metrics.across_loops(metrics.rows_removed_by_filter)?;
    let returned = metrics.total_actual_rows.unwrap_or(0.0);
    let ratio = removed / (returned + removed).max(1.0);
    if node.kind == NodeKind::SeqScan
        || removed < document.rules.limit(RuleLimit::FilterRows)
        || ratio < document.rules.limit(RuleLimit::FilterDiscarded)
    {
        return None;
    }
    Some(
        Diagnostic::new(
            RuleId::FilterDiscard,
            Severity::Low,
            format!(
                "{} filters out {} of what it reads",
                node.label(),
                percent(ratio)
            ),
            format!("Discarded {} rows, kept {}.", rows(removed), rows(returned)),
        )
        .advise("Push the predicate into an index condition so the rows are never read.")
        .index(candidate(node, document)),
    )
}

fn join_filter_discard(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let removed = metrics.across_loops(metrics.rows_removed_by_join_filter)?;
    if removed < document.rules.limit(RuleLimit::JoinFilterRows) {
        return None;
    }
    let returned = metrics.total_actual_rows.unwrap_or(0.0);
    Some(
        Diagnostic::new(
            RuleId::JoinFilterDiscard,
            if removed >= 1e6 {
                Severity::Moderate
            } else {
                Severity::Low
            },
            format!(
                "{} discards {} rows in its join filter",
                node.label(),
                rows(removed)
            ),
            format!(
                "The join produced {} candidate pairs and threw away {} of them. Conditions \
                 evaluated as a join filter cannot use an index.",
                rows(returned + removed),
                rows(removed)
            ),
        )
        .advise(
            "Express the condition as an equality on indexed columns so it becomes a hash or \
             index condition instead of a post-join filter.",
        ),
    )
}

fn nested_loop(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    if node.kind != NodeKind::NestedLoop {
        return None;
    }
    let inner = document.inner_child(node)?;
    let iterations = inner.metrics.actual_loops;
    let time = inner.metrics.inclusive_time?;
    if iterations < document.rules.limit(RuleLimit::NestedLoopRepeats)
        || (document.time_share(inner) < 0.15 && time < 100.0)
    {
        return None;
    }
    Some(
        Diagnostic::new(
            RuleId::NestedLoopBlowup,
            if iterations >= 100_000.0 {
                Severity::High
            } else {
                Severity::Moderate
            },
            format!("Nested loop runs its inner side {} times", rows(iterations)),
            format!(
                "{} executed {} times for a total of {}. Nested loops are only cheap when the \
                 inner side is a fast indexed lookup.",
                inner.label(),
                rows(iterations),
                duration(time)
            ),
        )
        .advise(
            "Usually caused by an underestimated outer row count. Fix the estimate, add an index \
             on the inner join key, or let the planner choose a hash join.",
        ),
    )
}
