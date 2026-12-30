//! What the plan's figures mean.

pub mod diagnostic;
pub mod index_advice;
mod metric_texts;
pub mod metrics;
pub mod node_guide;
pub mod pipeline;
pub mod plan;
mod plan_rules;
mod prose;
mod ranking;
mod resource_rules;
pub mod rule_form;
pub mod rule_settings;
pub mod stage;
pub mod stats;
pub mod summary;
mod work_rules;

use crate::model::document::ExplainDocument;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;
use diagnostic::{Diagnostic, RuleId, Severity};

/// Every finding on a plan, the ones that matter most first.
///
/// Rules are independent of each other and stay quiet on small numbers: a plan
/// with nothing wrong gives an empty list.
pub fn diagnose(document: &ExplainDocument) -> Vec<Diagnostic> {
    let mut findings = Vec::new();
    if !document.has_actuals() {
        findings.push(
            Diagnostic::new(
                RuleId::NoAnalyze,
                Severity::Info,
                "Plan was not run with ANALYZE",
                "Everything shown is the planner's estimate. Row counts, timings and buffer usage \
                 are unavailable, so estimation errors and spills cannot be detected.",
            )
            .advise(
                "Re-run with EXPLAIN (ANALYZE, BUFFERS) to execute the query and capture real \
                 measurements.",
            ),
        );
    }
    for node in &document.nodes {
        let mut found = work_rules::findings(node, document);
        found.extend(resource_rules::findings(node, document));
        for mut finding in found {
            finding.share = stake(finding.rule, node, document);
            finding.node_id = Some(node.id);
            finding.affected_node_ids = vec![node.id];
            findings.push(finding);
        }
    }
    findings.extend(plan_rules::findings(document));
    findings.retain(|finding| !document.rules.is_off(finding.rule));

    let mut findings = ranking::group_partitions(findings, document);
    ranking::rank(&mut findings);
    findings
}

/// How much of the plan's work a finding on `node` is about.
///
/// Usually the node's own. Two rules describe a cost that lands elsewhere: a
/// nested loop's is in the inner side it repeats, and a hash that spills makes
/// the join above it write and re-read the other input.
fn stake(rule: RuleId, node: &PlanNode, document: &ExplainDocument) -> f64 {
    match rule {
        RuleId::NestedLoopBlowup => document
            .inner_child(node)
            .map_or(0.0, |inner| document.subtree_share(inner)),
        RuleId::HashSpill => {
            let join = node
                .parent
                .map(|id| &document.nodes[id])
                .filter(|parent| parent.kind == NodeKind::HashJoin);
            document.time_share(node) + join.map_or(0.0, |join| document.time_share(join))
        }
        _ => document.time_share(node),
    }
}
