use super::foreign_key::ForeignKey;
use super::json::{self, Object};
use super::node::{BufferUsage, PlanNode};
use crate::analysis::diagnostic::{RuleId, Severity};
use crate::analysis::rule_settings::{RuleLimit, RuleSettings};
use std::collections::{HashMap, HashSet};

/// A trigger that fired while the statement ran.
#[derive(Clone, Debug, PartialEq)]
pub struct TriggerReport {
    pub name: String,
    /// The constraint it checks, for one that belongs to a constraint.
    pub constraint: Option<String>,
    pub relation: String,
    pub time: f64,
    pub calls: f64,
}

/// A parsed `EXPLAIN` result.
#[derive(Clone, Debug)]
pub struct ExplainDocument {
    /// Every node in printed order. Never empty; the first is the top.
    pub nodes: Vec<PlanNode>,
    pub planning_time: Option<f64>,
    pub execution_time: Option<f64>,
    pub triggers: Vec<TriggerReport>,
    /// Settings that were not at their defaults, by name.
    pub settings: Vec<(String, String)>,
    pub(crate) jit: Option<Object>,
    /// The statement the plan came from, when it is known.
    pub query_text: Option<String>,

    /// Nodes a `LIMIT` may have stopped early, whose short row counts are the
    /// limit at work and not a bad estimate.
    pub(crate) truncated_by_limit: HashSet<usize>,
    /// Nodes beneath a `Gather`, and how many processes ran them. There, loops
    /// usually count processes and not repeats.
    pub(crate) processes_by_node: HashMap<usize, i64>,
    /// The exclusive times added up. Shares are of this and not of the clock,
    /// which parallel workers would take past 100%.
    pub total_work: f64,

    /// Foreign keys nobody indexed, when the server was asked. The plan does not
    /// say, and only shows the time that checking one takes.
    pub unindexed_foreign_keys: Vec<ForeignKey>,

    /// Which rules to apply, and from where. Here and not an argument to
    /// `diagnose`, because a node's badge and the summary go by them too, and must
    /// not say otherwise than the findings.
    pub rules: RuleSettings,
}

impl ExplainDocument {
    pub fn root(&self) -> &PlanNode {
        &self.nodes[0]
    }

    pub fn children<'a>(&'a self, node: &'a PlanNode) -> impl Iterator<Item = &'a PlanNode> {
        node.children.iter().map(|&id| &self.nodes[id])
    }

    /// The node and everything beneath it.
    pub fn subtree(&self, node: &PlanNode) -> &[PlanNode] {
        &self.nodes[node.subtree()]
    }

    /// The side of a join that a nested loop repeats.
    pub fn inner_child<'a>(&'a self, node: &'a PlanNode) -> Option<&'a PlanNode> {
        self.children(node)
            .find(|child| child.parent_relationship.as_deref() == Some("Inner"))
            .or_else(|| node.children.get(1).map(|&id| &self.nodes[id]))
    }

    /// The first child rows flow in from, as opposed to a subquery hung off the
    /// node.
    pub(crate) fn first_input<'a>(&'a self, node: &'a PlanNode) -> Option<&'a PlanNode> {
        self.children(node).find(|child| {
            !matches!(
                child.parent_relationship.as_deref(),
                Some("InitPlan" | "SubPlan")
            )
        })
    }

    /// Whether the plan was run and not only estimated.
    pub fn has_actuals(&self) -> bool {
        self.root().metrics.actual_rows.is_some()
    }

    pub fn total_time(&self) -> Option<f64> {
        self.execution_time.or(self.root().metrics.inclusive_time)
    }

    /// Execution and planning: what somebody waited for.
    pub fn wall_time(&self) -> Option<f64> {
        Some(self.total_time()? + self.planning_time.unwrap_or(0.0))
    }

    pub fn total_buffers(&self) -> BufferUsage {
        self.root().metrics.buffers
    }

    pub fn used_parallel_workers(&self) -> bool {
        self.nodes
            .iter()
            .any(|node| node.metrics.workers_launched.unwrap_or(0) > 0)
    }

    pub(crate) fn jit_timing(&self) -> Option<(f64, i64)> {
        let jit = self.jit.as_ref()?;
        let total = jit
            .get("Timing")
            .and_then(|timing| timing.as_object())
            .and_then(|timing| json::get_number(timing, "Total"));
        Some((
            total.unwrap_or(0.0),
            json::get_integer(jit, "Functions").unwrap_or(0),
        ))
    }

    /// Whether the node's loops are processes that ran it once each. The inner
    /// side of a nested loop under a `Gather` has more loops than that: it is
    /// repeated in every process.
    pub fn loops_count_processes(&self, node: &PlanNode) -> bool {
        self.processes_by_node
            .get(&node.id)
            .is_some_and(|&processes| node.metrics.actual_loops <= processes as f64)
    }

    // --- Shares ---

    /// The node's share of the work, 0 to 1.
    pub fn time_share(&self, node: &PlanNode) -> f64 {
        match node.metrics.exclusive_time {
            Some(own) if self.total_work > 0.0 => (own / self.total_work).clamp(0.0, 1.0),
            _ => 0.0,
        }
    }

    pub fn cost_share(&self, node: &PlanNode) -> f64 {
        let total = self.root().metrics.total_cost;
        if total > 0.0 {
            (node.metrics.exclusive_cost / total).clamp(0.0, 1.0)
        } else {
            0.0
        }
    }

    /// Share of the work, or of the estimated cost when no time was measured.
    pub fn impact(&self, node: &PlanNode) -> f64 {
        if self.has_actuals() && self.total_work > 0.0 {
            self.time_share(node)
        } else {
            self.cost_share(node)
        }
    }

    /// Node ids with the largest share first.
    pub fn slowest_first(&self) -> Vec<usize> {
        let mut ids: Vec<usize> = (0..self.nodes.len()).collect();
        let share = |id: usize| self.impact(&self.nodes[id]);
        ids.sort_by(|&a, &b| share(b).total_cmp(&share(a)));
        ids
    }

    /// The nodes that were timed, the one with the most work of its own first.
    pub(crate) fn measured_slowest_first(&self) -> Vec<&PlanNode> {
        let time = |node: &PlanNode| node.metrics.exclusive_time.unwrap_or(0.0);
        let timed = |node: &&PlanNode| node.metrics.exclusive_time.is_some();
        let mut nodes: Vec<&PlanNode> = self.nodes.iter().filter(timed).collect();
        nodes.sort_by(|a, b| time(b).total_cmp(&time(a)));
        nodes
    }

    /// The nodes on the way from the top of the plan to this one, and everything
    /// beneath it: all that has a part in what it returns or in what becomes of
    /// that.
    pub fn is_on_path(&self, id: usize, selected: usize) -> bool {
        self.nodes[selected].subtree().contains(&id) || self.nodes[id].subtree().contains(&selected)
    }

    /// Too small a share to draw attention to.
    pub fn is_trivial(&self, node: &PlanNode) -> bool {
        self.impact(node) < 0.01
    }

    pub(crate) fn subtree_share(&self, node: &PlanNode) -> f64 {
        let sum: f64 = self.subtree(node).iter().map(|n| self.time_share(n)).sum();
        sum.min(1.0)
    }

    // --- Verdicts ---

    /// Whether the statement found nothing. A write reports no rows of its own, so
    /// for one it is what it was given.
    fn returned_nothing(&self) -> bool {
        let mut top = self.root();
        if top.node_type == "ModifyTable" {
            top = self.first_input(top).unwrap_or(top);
        }
        top.metrics.total_actual_rows == Some(0.0)
    }

    /// Whether an estimation error is the planner's. A LIMIT can cut a node
    /// short, never make it return more. And where there is nothing to be found, a
    /// planner that expected some was not wrong about the data: it cannot know that
    /// a value is missing.
    pub(crate) fn estimate_error_is_genuine(&self, node: &PlanNode) -> bool {
        node.metrics.estimation_factor.is_some()
            && (node.metrics.estimate_was_low
                || !(self.truncated_by_limit.contains(&node.id)
                    || node.metrics.total_actual_rows == Some(0.0) && self.returned_nothing()))
    }

    /// How serious the node's estimation error is, or None when it is not worth
    /// showing. Every frontend asks this; none compares the factor itself.
    pub fn estimate_severity(&self, node: &PlanNode) -> Option<Severity> {
        let metrics = &node.metrics;
        let factor = metrics.estimation_factor?;
        if self.rules.is_off(RuleId::RowMisestimate) || !self.estimate_error_is_genuine(node) {
            return None;
        }
        let rows = metrics.actual_rows.unwrap_or(0.0).max(metrics.plan_rows);
        if factor < self.rules.limit(RuleLimit::MisestimateFactor)
            || rows < self.rules.limit(RuleLimit::MisestimateRows)
        {
            return None;
        }
        // Too high an estimate wastes some memory. Too low a one is what runs a
        // nested loop a million times.
        Some(match factor {
            _ if !metrics.estimate_was_low => Severity::Moderate,
            f if f >= 1_000.0 => Severity::Critical,
            f if f >= 100.0 => Severity::High,
            _ => Severity::Moderate,
        })
    }

    /// Whether the node holds a large part of the plan's work. Never worse than
    /// moderate: some node always does, also in a plan that could not be better.
    pub fn hotspot_severity(&self, node: &PlanNode) -> Option<Severity> {
        let share = self.time_share(node);
        let time = node.metrics.exclusive_time.unwrap_or(0.0);
        let limit = |limit| self.rules.limit(limit);
        if self.rules.is_off(RuleId::Hotspot)
            || !self.has_actuals()
            || self.nodes.len() < 2
            || time < limit(RuleLimit::HotspotTime)
            || share < limit(RuleLimit::HotspotShare)
            || self.total_time().unwrap_or(0.0) < self.rules.short_query()
        {
            return None;
        }
        Some(if share >= 0.5 {
            Severity::Moderate
        } else {
            Severity::Low
        })
    }
}
