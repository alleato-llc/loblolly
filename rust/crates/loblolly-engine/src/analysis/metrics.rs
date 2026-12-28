//! Which figures are worth showing for a node, and what to call them.

use super::diagnostic::Severity;
use crate::format::{blocks, duration, factor, kilobytes, rows};
use crate::model::document::ExplainDocument;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;

/// The phase a figure comes from. That is what makes a plan readable: the planner
/// predicts, the executor measures, and plans go wrong in the gap.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MetricGroup {
    Predicted,
    Measured,
    Accuracy,
    Memory,
    DataAccess,
    Parallelism,
}

impl MetricGroup {
    pub fn title(self) -> &'static str {
        match self {
            Self::Predicted => "What the planner predicted",
            Self::Measured => "What actually happened",
            Self::Accuracy => "Was the prediction right?",
            Self::Memory => "Memory and spilling",
            Self::DataAccess => "Data access",
            Self::Parallelism => "Parallelism",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Metric {
    pub label: &'static str,
    pub value: String,
    /// Set when the figure is a problem.
    pub severity: Option<Severity>,
    /// True, and without meaning for this kind of node: the time a Limit takes.
    pub is_structural: bool,
}

fn metric(label: &'static str, value: impl Into<String>) -> Metric {
    Metric {
        label,
        value: value.into(),
        severity: None,
        is_structural: false,
    }
}

impl Metric {
    fn severity(mut self, severity: Option<Severity>) -> Self {
        self.severity = severity;
        self
    }

    fn moderate_if(self, is_problem: bool) -> Self {
        self.severity(is_problem.then_some(Severity::Moderate))
    }

    fn structural_if(mut self, is_structural: bool) -> Self {
        self.is_structural = is_structural;
        self
    }
}

/// The figures that apply to a node. Groups with none are left out.
pub fn metrics(node: &PlanNode, document: &ExplainDocument) -> Vec<(MetricGroup, Vec<Metric>)> {
    let groups: [(MetricGroup, Vec<Option<Metric>>); 6] = [
        (MetricGroup::Predicted, predicted(node)),
        (MetricGroup::Measured, measured(node, document)),
        (MetricGroup::Accuracy, vec![accuracy(node, document)]),
        (MetricGroup::Memory, memory(node)),
        (MetricGroup::DataAccess, data_access(node)),
        (MetricGroup::Parallelism, vec![workers(node)]),
    ];
    groups
        .into_iter()
        .map(|(group, metrics)| (group, metrics.into_iter().flatten().collect::<Vec<_>>()))
        .filter(|(_, metrics)| !metrics.is_empty())
        .collect()
}

fn predicted(node: &PlanNode) -> Vec<Option<Metric>> {
    let m = &node.metrics;
    // Absent with COSTS off, when a 0 would read as the planner's estimate.
    let has = |key: &str| node.raw.contains_key(key);
    vec![
        has("Plan Rows").then(|| metric("Rows expected", rows(m.plan_rows))),
        has("Total Cost").then(|| {
            let range = format!("{}…{}", rows(m.startup_cost), rows(m.total_cost));
            metric("Estimated cost", range)
        }),
        (m.plan_width > 0).then(|| metric("Row size", format!("{} bytes", m.plan_width))),
    ]
}

fn measured(node: &PlanNode, document: &ExplainDocument) -> Vec<Option<Metric>> {
    let m = &node.metrics;
    // These pass rows on and do nothing to them.
    let is_plumbing = node.kind.is_gather()
        || matches!(
            node.kind,
            NodeKind::Limit | NodeKind::Result | NodeKind::ProjectSet
        );
    let is_repeated = m.actual_loops > 1.0;
    let all_loops = if document.loops_count_processes(node) {
        "Rows across all processes"
    } else {
        "Rows across all runs"
    };
    vec![
        m.exclusive_time
            .map(|time| metric("Time in this node", duration(time)).structural_if(is_plumbing)),
        m.inclusive_time
            .map(|time| metric("Time including children", duration(time))),
        m.exclusive_time
            .filter(|_| document.total_work > 0.0)
            .map(|_| {
                let share = document.time_share(node) * 100.0;
                metric("Share of plan work", format!("{share:.1}%"))
                    .severity(document.hotspot_severity(node))
            }),
        m.actual_rows
            .map(|count| metric("Rows produced", rows(count))),
        is_repeated.then(|| metric("Times executed", rows(m.actual_loops))),
        m.total_actual_rows
            .filter(|_| is_repeated)
            .map(|count| metric(all_loops, rows(count))),
    ]
}

fn accuracy(node: &PlanNode, document: &ExplainDocument) -> Option<Metric> {
    const LABEL: &str = "Row estimate";
    let off = node.metrics.estimation_factor?;
    Some(if !document.estimate_error_is_genuine(node) {
        metric(LABEL, "not comparable here").structural_if(true)
    } else if off < 1.05 {
        metric(LABEL, "accurate")
    } else if off < 1.1 {
        metric(LABEL, "accurate, within 10%")
    } else {
        let direction = if node.metrics.estimate_was_low {
            "low"
        } else {
            "high"
        };
        metric(LABEL, format!("{} too {direction}", factor(off)))
            .severity(document.estimate_severity(node))
    })
}

fn memory(node: &PlanNode) -> Vec<Option<Metric>> {
    let m = &node.metrics;
    let contains = |text: &Option<String>, word: &str| {
        text.as_ref()
            .is_some_and(|text| text.to_lowercase().contains(word))
    };
    let on_disk = contains(&m.sort_space_type, "disk");
    vec![
        m.sort_method.as_ref().map(|method| {
            metric("Sort method", method).moderate_if(contains(&m.sort_method, "external"))
        }),
        m.sort_space_used_kb.map(|used| {
            let label = if on_disk {
                "Sort space on disk"
            } else {
                "Sort space in memory"
            };
            metric(label, kilobytes(used)).moderate_if(on_disk)
        }),
        m.hash_batches
            .map(|batches| metric("Hash batches", batches.to_string()).moderate_if(batches > 1)),
        m.peak_memory_usage_kb
            .map(|peak| metric("Peak memory", kilobytes(peak))),
    ]
}

fn data_access(node: &PlanNode) -> Vec<Option<Metric>> {
    let m = &node.metrics;
    let own = m.exclusive_buffers;
    let size = |label, count: i64| (count > 0).then(|| metric(label, blocks(count)));
    vec![
        size("Read from cache", own.shared_hit),
        size("Read from disk", own.shared_read),
        size("Pages dirtied", own.shared_dirtied),
        size("Pages written", own.shared_written),
        size("Temporary files", own.total_temp()).map(|metric| metric.moderate_if(true)),
        m.exclusive_io_read_time
            .filter(|&time| time > 0.0)
            .map(|time| metric("Time waiting on disk", duration(time))),
        m.heap_fetches
            .filter(|&fetches| fetches > 0.0)
            .map(|fetches| metric("Heap fetches", rows(fetches)).moderate_if(true)),
        m.across_loops(m.rows_removed_by_filter)
            .filter(|&removed| removed > 0.0)
            .map(|removed| {
                let read = removed + m.total_actual_rows.unwrap_or(0.0);
                metric("Rows read then discarded", rows(removed))
                    .moderate_if(removed / read.max(1.0) >= 0.9)
            }),
    ]
}

fn workers(node: &PlanNode) -> Option<Metric> {
    let planned = node.metrics.workers_planned?;
    Some(match node.metrics.workers_launched {
        Some(launched) => metric("Parallel workers", format!("{launched} of {planned}"))
            .moderate_if(launched < planned),
        None => metric("Parallel workers", format!("{planned} planned")),
    })
}
