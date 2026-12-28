//! Which figures are worth showing for a node, what to call them and what they
//! say.

use super::diagnostic::Severity;
use super::metric_texts as texts;
use crate::format::{blocks, duration, kilobytes, rows};
use crate::model::document::ExplainDocument;
use crate::model::json;
use crate::model::kind::NodeKind;
use crate::model::node::{PlanNode, CONDITION_KEYS};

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
    /// What EXPLAIN calls it, to look it up by.
    pub source: &'static str,
    pub value: String,
    /// What it says about this node.
    pub explanation: String,
    /// Set when the figure is a problem.
    pub severity: Option<Severity>,
    /// True, and without meaning for this kind of node: the time a Limit takes.
    pub is_structural: bool,
}

fn metric(
    label: &'static str,
    source: &'static str,
    value: impl Into<String>,
    explanation: impl Into<String>,
) -> Metric {
    Metric {
        label,
        source,
        value: value.into(),
        explanation: explanation.into(),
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
        has("Plan Rows").then(|| {
            metric(
                "Rows expected",
                "Plan Rows",
                rows(m.plan_rows),
                "How many rows the planner believed this node would produce, per execution. Chosen \
                 from table statistics before the query ran. Everything above this node -- join \
                 order, join strategy, memory sizing -- was decided on the strength of this number.",
            )
        }),
        has("Total Cost").then(|| {
            metric(
                "Estimated cost",
                "Startup Cost…Total Cost",
                format!("{}…{}", rows(m.startup_cost), rows(m.total_cost)),
                "The planner's own cost units -- not milliseconds, and not convertible to them. \
                 Only meaningful when compared with other nodes in this same plan. The first \
                 figure is the cost before the first row can be emitted; the second is the cost of \
                 running to completion. A large gap means this node has to do most of its work \
                 before producing anything.",
            )
        }),
        (m.plan_width > 0).then(|| {
            metric(
                "Row size",
                "Plan Width",
                format!("{} bytes", m.plan_width),
                "Estimated average width of each row leaving this node. Multiplied by the row \
                 count, this is what has to fit in work_mem for sorts and hash tables -- wide rows \
                 spill sooner.",
            )
        }),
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
        m.exclusive_time.map(|time| {
            metric(
                "Time in this node",
                "Actual Total Time × loops, minus children",
                duration(time),
                texts::own_time(node, document),
            )
            .structural_if(is_plumbing)
        }),
        m.inclusive_time.map(|time| {
            metric(
                "Time including children",
                "Actual Total Time × loops",
                duration(time),
                "Everything beneath this node as well as the node itself. This is the elapsed time \
                 from starting the subtree to finishing it, so it only tells you where time went \
                 when compared with the same figure on the children.",
            )
        }),
        m.exclusive_time
            .filter(|_| document.total_work > 0.0)
            .map(|_| {
                metric(
                    "Share of plan work",
                    "derived",
                    format!("{:.1}%", document.time_share(node) * 100.0),
                    texts::share(document),
                )
                .severity(document.hotspot_severity(node))
            }),
        m.actual_rows.map(|count| {
            metric(
                "Rows produced",
                "Actual Rows",
                rows(count),
                texts::rows_produced(node, document),
            )
        }),
        is_repeated.then(|| {
            metric(
                "Times executed",
                "Actual Loops",
                rows(m.actual_loops),
                texts::loops(node, document),
            )
        }),
        m.total_actual_rows.filter(|_| is_repeated).map(|count| {
            metric(
                all_loops,
                "Actual Rows × Actual Loops",
                rows(count),
                texts::rows_in_all(node, document),
            )
        }),
    ]
}

fn accuracy(node: &PlanNode, document: &ExplainDocument) -> Option<Metric> {
    let off = node.metrics.estimation_factor?;
    let is_genuine = document.estimate_error_is_genuine(node);
    let verdict = if !is_genuine {
        "not comparable here".into()
    } else if off < 1.05 {
        "accurate".into()
    } else if off < 1.1 {
        "accurate, within 10%".into()
    } else {
        texts::off_by(off, node.metrics.estimate_was_low)
    };
    Some(
        metric(
            "Row estimate",
            "Plan Rows vs Actual Rows",
            verdict,
            texts::estimate(node, document),
        )
        .severity(document.estimate_severity(node))
        .structural_if(!is_genuine),
    )
}

fn memory(node: &PlanNode) -> Vec<Option<Metric>> {
    let m = &node.metrics;
    let contains = |text: &Option<String>, word: &str| {
        text.as_ref()
            .is_some_and(|text| text.to_lowercase().contains(word))
    };
    let on_disk = contains(&m.sort_space_type, "disk");
    let spilled = contains(&m.sort_method, "external");
    vec![
        m.sort_method.as_ref().map(|method| {
            let explanation = if spilled {
                "The sort did not fit in work_mem and was written to disk in runs, then merged \
                 back. That is disk I/O the query would not do at all with enough memory."
            } else {
                "The sort completed in memory. \"top-N heapsort\" means a LIMIT let it keep only \
                 the rows it needed rather than sorting everything."
            };
            metric("Sort method", "Sort Method", method, explanation).moderate_if(spilled)
        }),
        m.sort_space_used_kb.map(|used| {
            let (label, explanation) = if on_disk {
                (
                    "Sort space on disk",
                    "How much temporary disk the sort needed. work_mem would have to be at least \
                     this large for the sort to stay in memory.",
                )
            } else {
                (
                    "Sort space in memory",
                    "How much memory the sort used, comfortably within work_mem.",
                )
            };
            metric(label, "Sort Space Used", kilobytes(used), explanation).moderate_if(on_disk)
        }),
        m.hash_batches.map(|batches| {
            let original = m.original_hash_batches.unwrap_or(batches);
            metric(
                "Hash batches",
                "Hash Batches",
                batches.to_string(),
                texts::hash_batches(batches, original),
            )
            .moderate_if(batches > 1)
        }),
        m.peak_memory_usage_kb.map(|peak| {
            metric(
                "Peak memory",
                "Peak Memory Usage",
                kilobytes(peak),
                "The most memory this node held at once. Compare against work_mem: if they are \
                 close, this node is on the edge of spilling to disk.",
            )
        }),
    ]
}

fn data_access(node: &PlanNode) -> Vec<Option<Metric>> {
    let m = &node.metrics;
    let own = m.exclusive_buffers;
    let size = |label, source, count: i64, explanation: &str| {
        (count > 0).then(|| metric(label, source, blocks(count), explanation))
    };
    vec![
        size(
            "Read from cache",
            "Shared Hit Blocks",
            own.shared_hit,
            &format!(
                "Data this node found already in Postgres's shared buffers, costing no disk I/O. \
                 {} blocks of 8 kB.",
                own.shared_hit
            ),
        ),
        size(
            "Read from disk",
            "Shared Read Blocks",
            own.shared_read,
            "Data that was not cached and had to be fetched from the operating system or disk. On \
             a repeat run much of this usually becomes cache hits, so timings that lean on this \
             figure will improve on their own.",
        ),
        size(
            "Pages dirtied",
            "Shared Dirtied Blocks",
            own.shared_dirtied,
            "Pages this node modified, which must eventually be written back to disk. Even a \
             SELECT can dirty pages by setting hint bits on rows it is the first to read after a \
             write.",
        ),
        size(
            "Pages written",
            "Shared Written Blocks",
            own.shared_written,
            "Dirty pages this node had to write out itself to free space in shared buffers, rather \
             than leaving them to the background writer. A sign of memory pressure in the buffer \
             cache.",
        ),
        size(
            "Temporary files",
            "Temp Read + Written Blocks",
            own.total_temp(),
            "Scratch data spilled to disk because it did not fit in work_mem, then read back. \
             Unlike table reads this is pure overhead -- with enough memory it would not happen at \
             all.",
        )
        .map(|metric| metric.moderate_if(true)),
        m.exclusive_io_read_time
            .filter(|&time| time > 0.0)
            .map(|time| {
                metric(
                    "Time waiting on disk",
                    "I/O Read Time",
                    duration(time),
                    "Time this node itself spent blocked on reads, summed over any parallel \
                     processes. Only recorded when the server has track_io_timing on. Subtract \
                     this from the node's own time to see how much was actual computation.",
                )
            }),
        m.heap_fetches
            .filter(|&fetches| fetches > 0.0)
            .map(|fetches| {
                metric(
                    "Heap fetches",
                    "Heap Fetches",
                    rows(fetches),
                    "An index-only scan still had to visit the table this many times, because the \
                     visibility map did not confirm the rows were visible to every transaction. \
                     VACUUM refreshes that map and removes these.",
                )
                .moderate_if(true)
            }),
        m.across_loops(m.rows_removed_by_filter)
            .filter(|&removed| removed > 0.0)
            .map(|removed| {
                let read = removed + m.total_actual_rows.unwrap_or(0.0);
                let ratio = removed / read.max(1.0);
                metric(
                    "Rows read then discarded",
                    "Rows Removed by Filter",
                    rows(removed),
                    texts::discarded(read, ratio),
                )
                .moderate_if(ratio >= 0.9)
            }),
    ]
}

fn workers(node: &PlanNode) -> Option<Metric> {
    let planned = node.metrics.workers_planned?;
    let launched = node.metrics.workers_launched;
    let (source, value) = match launched {
        Some(launched) => (
            "Workers Launched / Planned",
            format!("{launched} of {planned}"),
        ),
        None => ("Workers Planned", format!("{planned} planned")),
    };
    let explanation = texts::workers(planned, launched);
    Some(
        metric("Parallel workers", source, value, explanation)
            .moderate_if(launched.is_some_and(|launched| launched < planned)),
    )
}

/// EXPLAIN's keys that are shown some other way: as a figure above, or in a
/// node's name, place in the tree or conditions.
const SHOWN_ELSEWHERE: [&str; 42] = [
    "Plans",
    "Node Type",
    "Strategy",
    "Parallel Aware",
    "Relation Name",
    "Schema",
    "Alias",
    "Index Name",
    "CTE Name",
    "Function Name",
    "Subplan Name",
    "Parent Relationship",
    "Join Type",
    "Output",
    "Plan Rows",
    "Startup Cost",
    "Total Cost",
    "Plan Width",
    "Actual Total Time",
    "Actual Startup Time",
    "Actual Rows",
    "Actual Loops",
    "Sort Method",
    "Sort Space Used",
    "Sort Space Type",
    "Hash Batches",
    "Original Hash Batches",
    "Hash Buckets",
    "Original Hash Buckets",
    "Peak Memory Usage",
    "Shared Hit Blocks",
    "Shared Read Blocks",
    "Shared Dirtied Blocks",
    "Shared Written Blocks",
    "Temp Read Blocks",
    "Temp Written Blocks",
    "I/O Read Time",
    "Shared I/O Read Time",
    "Heap Fetches",
    "Rows Removed by Filter",
    "Workers Planned",
    "Workers Launched",
];

/// Whatever else EXPLAIN said about a node, by name, so that nothing is hidden.
pub fn other_fields(node: &PlanNode) -> Vec<(&str, String)> {
    let is_condition = |key: &str| CONDITION_KEYS.contains(&key);
    node.raw
        .iter()
        .filter(|(key, _)| !SHOWN_ELSEWHERE.contains(&key.as_str()) && !is_condition(key))
        .map(|(key, value)| (key.as_str(), json::display(value)))
        .collect()
}
