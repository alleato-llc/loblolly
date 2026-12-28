use super::json::{self, Object};
use super::kind::NodeKind;
use std::ops::{Add, Range, Sub};

/// Buffer counts for a node, from `EXPLAIN (BUFFERS)`. Totals, not per loop.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct BufferUsage {
    pub shared_hit: i64,
    pub shared_read: i64,
    pub shared_dirtied: i64,
    pub shared_written: i64,
    pub local_hit: i64,
    pub local_read: i64,
    pub local_dirtied: i64,
    pub local_written: i64,
    pub temp_read: i64,
    pub temp_written: i64,
}

impl BufferUsage {
    pub fn is_empty(self) -> bool {
        self == Self::default()
    }

    /// Blocks that came from outside shared buffers.
    pub fn total_read(self) -> i64 {
        self.shared_read + self.local_read
    }

    /// Temporary blocks in both directions, so about twice what spilled.
    pub fn total_temp(self) -> i64 {
        self.temp_read + self.temp_written
    }

    /// None when nothing was touched.
    pub fn cache_hit_ratio(self) -> Option<f64> {
        let touched = self.shared_hit + self.shared_read;
        (touched > 0).then_some(self.shared_hit as f64 / touched as f64)
    }

    fn zip(self, other: Self, combine: impl Fn(i64, i64) -> i64) -> Self {
        Self {
            shared_hit: combine(self.shared_hit, other.shared_hit),
            shared_read: combine(self.shared_read, other.shared_read),
            shared_dirtied: combine(self.shared_dirtied, other.shared_dirtied),
            shared_written: combine(self.shared_written, other.shared_written),
            local_hit: combine(self.local_hit, other.local_hit),
            local_read: combine(self.local_read, other.local_read),
            local_dirtied: combine(self.local_dirtied, other.local_dirtied),
            local_written: combine(self.local_written, other.local_written),
            temp_read: combine(self.temp_read, other.temp_read),
            temp_written: combine(self.temp_written, other.temp_written),
        }
    }
}

impl Add for BufferUsage {
    type Output = Self;
    fn add(self, other: Self) -> Self {
        self.zip(other, i64::saturating_add)
    }
}

/// Never below zero: a parent's count can be short of its children's.
impl Sub for BufferUsage {
    type Output = Self;
    fn sub(self, other: Self) -> Self {
        self.zip(other, |a, b| a.saturating_sub(b).max(0))
    }
}

/// Figures for one node, as reported and as derived.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct NodeMetrics {
    pub actual_loops: f64,
    /// Time per loop times loops, in milliseconds, with everything beneath.
    pub inclusive_time: Option<f64>,
    /// The node's own work. The figure worth ranking by.
    pub exclusive_time: Option<f64>,

    pub plan_rows: f64,
    /// Rows from a single loop.
    pub actual_rows: Option<f64>,
    /// Rows from all of them.
    pub total_actual_rows: Option<f64>,

    pub plan_width: i64,

    pub startup_cost: f64,
    pub total_cost: f64,
    pub exclusive_cost: f64,

    pub buffers: BufferUsage,
    pub exclusive_buffers: BufferUsage,
    /// Time blocked on reads, including beneath this node.
    pub io_read_time: Option<f64>,
    pub exclusive_io_read_time: Option<f64>,

    pub workers_planned: Option<i64>,
    pub workers_launched: Option<i64>,

    pub rows_removed_by_filter: Option<f64>,
    pub rows_removed_by_join_filter: Option<f64>,
    pub rows_removed_by_index_recheck: Option<f64>,
    pub heap_fetches: Option<f64>,

    pub sort_method: Option<String>,
    pub sort_space_used_kb: Option<f64>,
    pub sort_space_type: Option<String>,

    pub hash_batches: Option<i64>,
    pub original_hash_batches: Option<i64>,
    pub peak_memory_usage_kb: Option<f64>,

    /// How far the row estimate was from reality, always at least 1. None when
    /// there is nothing to compare.
    pub estimation_factor: Option<f64>,
    /// More rows arrived than were predicted: the direction that does damage.
    pub estimate_was_low: bool,
}

impl NodeMetrics {
    /// Whether the executor ever reached this node.
    pub fn was_executed(&self) -> bool {
        self.actual_loops > 0.0
    }

    /// Scales a per-loop average up to a total. `Heap Fetches` and buffer counts
    /// are totals already and must not go through this.
    pub fn across_loops(&self, per_loop: Option<f64>) -> Option<f64> {
        per_loop.map(|value| value * self.actual_loops)
    }
}

pub(crate) const CONDITION_KEYS: [&str; 14] = [
    "Index Cond",
    "Recheck Cond",
    "Filter",
    "One-Time Filter",
    "Hash Cond",
    "Merge Cond",
    "Join Filter",
    "TID Cond",
    "Sort Key",
    "Group Key",
    "Hash Key",
    "Presorted Key",
    "Cache Key",
    "Conflict Filter",
];

/// One node of a plan. Refers to its relatives by id, which is the index into
/// `ExplainDocument::nodes`.
#[derive(Clone, Debug)]
pub struct PlanNode {
    /// Position in the printed plan, from 0.
    pub id: usize,
    pub parent: Option<usize>,
    pub children: Vec<usize>,
    /// One past the last node of this subtree: ids are in printed order, so a
    /// subtree is a range.
    pub(crate) end: usize,
    pub depth: usize,

    pub node_type: String,
    pub kind: NodeKind,
    pub metrics: NodeMetrics,
    /// The original JSON, without the nested `Plans`.
    pub raw: Object,

    pub relation_name: Option<String>,
    pub schema_name: Option<String>,
    pub alias: Option<String>,
    pub index_name: Option<String>,
    pub cte_name: Option<String>,
    pub function_name: Option<String>,
    pub subplan_name: Option<String>,
    pub parent_relationship: Option<String>,
    pub join_type: Option<String>,
    pub parallel_aware: bool,
}

impl PlanNode {
    /// The ids of this node and everything beneath it.
    pub fn subtree(&self) -> Range<usize> {
        self.id..self.end
    }

    /// `schema.table`, leaving out `public`.
    pub fn qualified_relation(&self) -> Option<String> {
        let relation = self.relation_name.as_ref()?;
        Some(match self.schema_name.as_deref() {
            Some(schema) if schema != "public" => format!("{schema}.{relation}"),
            _ => relation.clone(),
        })
    }

    /// What the node is called: psql's name for it, not the JSON's.
    pub fn title(&self) -> String {
        let mut text = match (self.node_type.as_str(), self.kind) {
            ("Aggregate", NodeKind::HashAggregate) => "HashAggregate".to_string(),
            ("Aggregate", NodeKind::GroupAggregate) => "GroupAggregate".to_string(),
            (name, _) => name.to_string(),
        };
        if let Some(join) = self.join_type.as_deref() {
            if join != "Inner" && self.kind.is_join() {
                text = format!("{join} {text}");
            }
        }
        if self.parallel_aware {
            text = format!("Parallel {text}");
        }
        text
    }

    /// The object the node works on, if any.
    pub fn subject(&self) -> Option<String> {
        match self.kind {
            NodeKind::IndexScan | NodeKind::IndexOnlyScan | NodeKind::BitmapIndexScan => self
                .index_name
                .clone()
                .or_else(|| self.qualified_relation()),
            NodeKind::CteScan | NodeKind::WorkTableScan => {
                self.cte_name.clone().or_else(|| self.relation_name.clone())
            }
            NodeKind::FunctionScan | NodeKind::TableFuncScan => self.function_name.clone(),
            _ => self.qualified_relation(),
        }
    }

    /// `Seq Scan on shop.orders`. Uses the title, so a finding and the tree never
    /// give one node two names.
    pub fn label(&self) -> String {
        match self.subject() {
            Some(subject) => format!("{} on {subject}", self.title()),
            None => self.title(),
        }
    }

    /// Expressions the node tests, sorts or groups by, in the order they are
    /// worth reading.
    pub fn conditions(&self) -> Vec<(&'static str, String)> {
        CONDITION_KEYS
            .into_iter()
            .filter_map(|key| Some((key, json::display(self.raw.get(key)?))))
            .filter(|(_, text)| !text.is_empty())
            .collect()
    }

    /// The columns the node passes on.
    pub fn output(&self) -> Vec<String> {
        let columns = self.raw.get("Output").and_then(|value| value.as_array());
        columns
            .into_iter()
            .flatten()
            .filter_map(json::text)
            .collect()
    }

    pub fn is_init_plan(&self) -> bool {
        self.parent_relationship.as_deref() == Some("InitPlan")
    }

    /// The CTE this subplan computes, from a name like `CTE tree`.
    pub fn defined_cte_name(&self) -> Option<&str> {
        if !self.is_init_plan() {
            return None;
        }
        self.subplan_name.as_deref()?.strip_prefix("CTE ")
    }

    /// `e` for an alias like `e_12`, which is how Postgres names the partitions
    /// of `events e`.
    pub(crate) fn partition_alias_base(&self) -> Option<&str> {
        let (base, suffix) = self.alias.as_deref()?.rsplit_once('_')?;
        let numbered = !suffix.is_empty() && suffix.chars().all(char::is_numeric);
        (numbered && !base.is_empty()).then_some(base)
    }

    /// Whether any of the node's expressions contain `text`.
    pub(crate) fn mentions(&self, text: &str) -> bool {
        self.raw
            .iter()
            .any(|(key, value)| key != "Subplan Name" && json::display(value).contains(text))
    }

    pub(crate) fn raw_number(&self, key: &str) -> Option<f64> {
        json::get_number(&self.raw, key)
    }
}
