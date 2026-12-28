//! The handful of figures that sum a plan up.

use super::diagnostic::Severity;
use super::prose::furthest_off;
use super::rule_settings::RuleLimit;
use crate::format::{blocks, duration, factor, percent, rows};
use crate::model::document::ExplainDocument;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Stat {
    pub label: &'static str,
    pub value: String,
    /// What to read the value against.
    pub caption: Option<String>,
    /// Set when the figure is a problem.
    pub severity: Option<Severity>,
    /// What the figure is and where it comes from.
    pub explanation: &'static str,
}

pub fn stats(document: &ExplainDocument) -> Vec<Stat> {
    [
        execution(document),
        Some(size(document)),
        hotspot(document),
        worst_estimate(document),
        buffers_read(document),
        temp_files(document),
    ]
    .into_iter()
    .flatten()
    .collect()
}

fn execution(document: &ExplainDocument) -> Option<Stat> {
    Some(Stat {
        label: "Execution",
        value: duration(document.execution_time?),
        caption: document
            .planning_time
            .map(|time| format!("planning {}", duration(time))),
        severity: None,
        explanation: "Wall-clock time the server spent running the query, excluding planning and \
                      excluding the time to send results back to the client. This is the \
                      'Execution Time' line of EXPLAIN ANALYZE.",
    })
}

fn size(document: &ExplainDocument) -> Stat {
    let nodes = document.nodes.len();
    match document.root().metrics.total_actual_rows {
        Some(returned) => Stat {
            label: "Rows returned",
            value: rows(returned),
            caption: Some(format!("{nodes} plan nodes")),
            severity: None,
            explanation: "Rows the top node of the plan emitted -- what the client actually \
                          received. Far smaller than the rows read internally whenever the query \
                          filters or aggregates.",
        },
        None => Stat {
            label: "Plan nodes",
            value: nodes.to_string(),
            caption: Some(format!(
                "estimated {} rows",
                rows(document.root().metrics.plan_rows)
            )),
            severity: None,
            explanation: "Number of steps in the execution plan. Without ANALYZE only the \
                          planner's estimates are available.",
        },
    }
}

fn hotspot(document: &ExplainDocument) -> Option<Stat> {
    if document.total_work <= 0.0 {
        return None;
    }
    let node = *document.measured_slowest_first().first()?;
    Some(Stat {
        label: "Hotspot",
        value: node.title(),
        caption: Some(format!(
            "{} of plan work",
            percent(document.time_share(node))
        )),
        severity: document.hotspot_severity(node),
        explanation: "The node that spent the most time on its own work, as opposed to waiting on \
                      its children. This is where to look first, though a node can be expensive \
                      and still be the right plan.",
    })
}

fn worst_estimate(document: &ExplainDocument) -> Option<Stat> {
    let candidates = document.nodes.iter().filter(|node| {
        let metrics = &node.metrics;
        // On a handful of rows, any factor is noise.
        document.estimate_error_is_genuine(node)
            && metrics.actual_rows.unwrap_or(0.0).max(metrics.plan_rows)
                >= document.rules.limit(RuleLimit::MisestimateRows)
    });
    let node = furthest_off(candidates)?;
    let direction = if node.metrics.estimate_was_low {
        "low"
    } else {
        "high"
    };
    Some(Stat {
        label: "Worst estimate",
        value: format!(
            "{} {direction}",
            factor(node.metrics.estimation_factor.unwrap_or(1.0))
        ),
        caption: Some(node.subject().unwrap_or_else(|| node.title())),
        // None below the size worth reporting: then the figure reassures.
        severity: document.estimate_severity(node),
        explanation: "The largest gap between predicted and actual row counts anywhere in the \
                      plan. Under-estimates are the dangerous direction: they push the planner \
                      toward nested loops and undersized hash tables. Nodes cut short by a LIMIT \
                      are excluded, since the limit rather than the planner explains those.",
    })
}

fn buffers_read(document: &ExplainDocument) -> Option<Stat> {
    let buffers = document.total_buffers();
    let ratio = buffers.cache_hit_ratio();
    (!buffers.is_empty()).then(|| Stat {
        label: "Buffers read",
        value: blocks(buffers.total_read()),
        caption: ratio.map(|ratio| format!("{} cache hit", percent(ratio))),
        severity: ratio
            .is_some_and(|ratio| ratio < 0.5)
            .then_some(Severity::Low),
        explanation: "Table and index data fetched from outside Postgres's shared buffers. A low \
                      cache-hit ratio means these timings reflect a cold cache and will improve \
                      on a repeat run.",
    })
}

fn temp_files(document: &ExplainDocument) -> Option<Stat> {
    let written = document.total_buffers().temp_written;
    (written > 0).then(|| Stat {
        label: "Temp files",
        value: blocks(written),
        caption: Some("spilled to disk".into()),
        severity: Some(Severity::Moderate),
        explanation: "Scratch data written to disk because it did not fit in work_mem, then read \
                      back. Pure overhead -- with enough memory this would be zero.",
    })
}
