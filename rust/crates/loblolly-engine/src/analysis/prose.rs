//! A plan explained in the order somebody would want to read it: its shape,
//! where the time went, whether the planner was well informed, and what to do.

use super::diagnostic::{Diagnostic, RuleId, Severity};
use super::rule_settings::RuleLimit;
use crate::format::{blocks, duration, factor, percent, rows};
use crate::model::document::ExplainDocument;
use crate::model::node::PlanNode;
use std::collections::{BTreeMap, BTreeSet};

pub fn paragraphs(document: &ExplainDocument, findings: &[Diagnostic]) -> Vec<String> {
    [
        Some(shape(document)),
        timing(document),
        estimation(document),
        memory(document, findings),
        reads(document),
        advice(findings),
    ]
    .into_iter()
    .flatten()
    .collect()
}

/// `1 node`, `2 nodes`
fn count(number: impl Into<i64>, noun: &str) -> String {
    let number = number.into();
    format!("{number} {noun}{}", if number == 1 { "" } else { "s" })
}

fn shape(document: &ExplainDocument) -> String {
    let nodes = &document.nodes;
    let depth = nodes.iter().map(|node| node.depth).max().unwrap_or(0) + 1;
    let mut text = format!(
        "The plan has {} nested {} deep",
        count(nodes.len() as i64, "node"),
        count(depth as i64, "level")
    );
    let relations: BTreeSet<String> = nodes
        .iter()
        .filter(|node| node.kind.is_scan())
        .filter_map(PlanNode::qualified_relation)
        .collect();
    if !relations.is_empty() {
        let names: Vec<String> = relations.into_iter().collect();
        text += &format!(
            ", reading {} ({})",
            count(names.len() as i64, "relation"),
            names.join(", ")
        );
    }
    text += ".";

    let mut joins: BTreeMap<String, usize> = BTreeMap::new();
    for node in nodes.iter().filter(|node| node.kind.is_join()) {
        *joins.entry(node.node_type.to_lowercase()).or_default() += 1;
    }
    if !joins.is_empty() {
        let mut kinds: Vec<String> = joins
            .iter()
            .map(|(kind, n)| format!("{n} {kind}"))
            .collect();
        kinds.sort();
        text += &format!(" It joins them with {}.", kinds.join(" and "));
    }
    let workers = nodes
        .iter()
        .filter_map(|node| node.metrics.workers_launched);
    if let Some(workers) = workers.max().filter(|&workers| workers > 0) {
        text += &format!(
            " Execution was parallelised across {} plus the leader.",
            count(workers, "worker")
        );
    }
    text
}

fn timing(document: &ExplainDocument) -> Option<String> {
    let total = document.total_time().filter(|&total| total > 0.0)?;
    if !document.has_actuals() {
        return None;
    }
    let time = |node: &PlanNode| node.metrics.exclusive_time.unwrap_or(0.0);
    let mut heavy: Vec<&PlanNode> = document
        .nodes
        .iter()
        .filter(|node| document.time_share(node) >= 0.05)
        .collect();
    heavy.sort_by(|a, b| time(b).total_cmp(&time(a)));
    let (top, others) = heavy.split_first()?;
    let share = document.time_share(top);
    // Workers' time adds up to more than the clock's, so say what it is a share of.
    let basis = if document.used_parallel_workers() {
        "the plan's total work"
    } else {
        "execution time"
    };

    let mut text = if share >= 0.5 {
        format!(
            "Work is dominated by a single node: {} accounts for {} of {basis} ({} of its own \
             work, against {} on the clock).",
            top.label(),
            percent(share),
            duration(time(top)),
            duration(total)
        )
    } else {
        format!(
            "The heaviest node is {} at {} of {basis} ({}).",
            top.label(),
            percent(share),
            duration(time(top))
        )
    };
    let others: Vec<String> = others
        .iter()
        .take(2)
        .map(|node| format!("{} at {}", node.label(), percent(document.time_share(node))))
        .collect();
    if !others.is_empty() {
        text += &format!(" It is followed by {}.", others.join(", and "));
    } else if share < 0.5 {
        text += " The remaining time is spread thinly across the rest of the plan, so there is no \
                 single node to target.";
    }
    Some(text)
}

fn off(node: &PlanNode) -> f64 {
    node.metrics.estimation_factor.unwrap_or(0.0)
}

/// The node with the worst estimate, and the first of equals, where `max_by`
/// would take the last.
pub(super) fn furthest_off<'a>(nodes: impl Iterator<Item = &'a PlanNode>) -> Option<&'a PlanNode> {
    nodes.reduce(|worst, node| if off(node) > off(worst) { node } else { worst })
}

fn estimation(document: &ExplainDocument) -> Option<String> {
    // With the rule off there is nothing to go by, and so nothing to vouch for.
    if !document.has_actuals() || document.rules.is_off(RuleId::RowMisestimate) {
        return None;
    }
    let bad: Vec<&PlanNode> = document
        .nodes
        .iter()
        .filter(|node| document.estimate_severity(node).is_some())
        .collect();
    let Some(worst) = furthest_off(bad.iter().copied()) else {
        return Some(
            "The planner's row estimates track reality closely throughout, so its choice of join \
             and scan strategies was made on good information."
                .into(),
        );
    };
    let was_low = worst.metrics.estimate_was_low;
    let mut text = format!(
        "Row estimates are unreliable here. {} was expected to produce {} rows but produced {} — \
         {} {} than predicted.",
        worst.label(),
        rows(worst.metrics.plan_rows),
        rows(worst.metrics.actual_rows),
        factor(off(worst)),
        if was_low { "more" } else { "fewer" }
    );
    if was_low {
        text += " Because the planner expected far fewer rows, every decision above this node — \
                 join order, join strategy, memory sizing — was made on a false premise.";
    }
    if bad.len() > 1 {
        let least = factor(document.rules.limit(RuleLimit::MisestimateFactor));
        text += &format!(" {} nodes are off by {least} or more.", bad.len());
    }
    Some(text)
}

fn memory(document: &ExplainDocument, findings: &[Diagnostic]) -> Option<String> {
    let spills: Vec<String> = findings
        .iter()
        .filter(|finding| matches!(finding.rule, RuleId::DiskSort | RuleId::HashSpill))
        .map(|finding| {
            let (first, rest) = finding.title.split_at(1);
            first.to_lowercase() + rest
        })
        .collect();
    if spills.is_empty() {
        return None;
    }
    let mut text = format!(
        "Parts of this query did not fit in memory. {}.",
        spills.join("; ")
    );
    let written = document.total_buffers().temp_written;
    if written > 0 {
        text += &format!(
            " In total {} of temporary files were written and read back, which is disk I/O the \
             query would not do at all with enough work_mem.",
            blocks(written)
        );
    }
    Some(text)
}

fn reads(document: &ExplainDocument) -> Option<String> {
    let buffers = document.total_buffers();
    let ratio = buffers.cache_hit_ratio()?;
    let read = buffers.total_read();
    // A cold cache on a small read is not worth a paragraph.
    if read == 0 || (read < 1_000 && ratio >= 0.5) {
        return None;
    }
    let mut text = format!(
        "The query touched {} of table and index data, {} of it already in shared buffers.",
        blocks(buffers.shared_hit + buffers.shared_read),
        percent(ratio)
    );
    if ratio < 0.5 {
        text += " More than half came from outside the cache, so these timings reflect a cold \
                 cache and will improve on a repeat run.";
    }
    Some(text)
}

/// The changes worth most first. Severity says how bad a finding is, and share how
/// much of the query it is about.
fn advice(findings: &[Diagnostic]) -> Option<String> {
    let mut worthwhile: Vec<&Diagnostic> = findings
        .iter()
        .filter(|f| f.rule != RuleId::Hotspot && f.severity >= Severity::Moderate)
        .collect();
    if worthwhile.is_empty() {
        return None;
    }
    worthwhile.sort_by(|a, b| b.share.total_cmp(&a.share));
    // Several nodes often call for the same thing.
    let mut changes: Vec<&str> = Vec::new();
    for change in worthwhile
        .iter()
        .filter_map(|f| f.recommendation.as_deref())
    {
        if !changes.contains(&change) {
            changes.push(change);
        }
    }
    let changes: Vec<String> = changes
        .iter()
        .take(3)
        .enumerate()
        .map(|(index, change)| format!("({}) {change}", index + 1))
        .collect();
    Some(format!("Highest-value changes: {}", changes.join(" ")))
}
