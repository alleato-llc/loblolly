//! The order findings are shown in, and folding the ones that repeat.

use super::diagnostic::{Diagnostic, RuleId};
use crate::model::document::ExplainDocument;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;
use std::collections::HashMap;

/// Worst first, then by how much of the plan's work is at stake, then by
/// position so that the order is stable.
pub fn rank(findings: &mut [Diagnostic]) {
    findings.sort_by(|a, b| {
        b.severity
            .cmp(&a.severity)
            .then(b.share.total_cmp(&a.share))
            .then(a.node_id.cmp(&b.node_id))
    });
}

/// One finding per partitioned table instead of one per partition.
///
/// Partitions share their columns, their indexes and usually their problem, and
/// forty copies of one finding bury whatever else is wrong.
pub fn group_partitions(findings: Vec<Diagnostic>, document: &ExplainDocument) -> Vec<Diagnostic> {
    let mut tables = HashMap::new();
    assign_tables(document, document.root(), None, &mut tables);

    let mut groups: Vec<Vec<Diagnostic>> = Vec::new();
    let mut group_of: HashMap<(RuleId, &TableKey), usize> = HashMap::new();
    for finding in findings {
        let table = finding.node_id.and_then(|id| tables.get(&id));
        let index = match table {
            Some(table) => *group_of
                .entry((finding.rule, table))
                .or_insert(groups.len()),
            None => groups.len(),
        };
        if index == groups.len() {
            groups.push(Vec::new());
        }
        groups[index].push(finding);
    }
    groups.into_iter().filter_map(merge).collect()
}

fn merge(mut group: Vec<Diagnostic>) -> Option<Diagnostic> {
    let found_on: Vec<usize> = group.iter().filter_map(|f| f.node_id).collect();
    let share: f64 = group.iter().map(|f| f.share).sum();
    rank(&mut group);
    let count = group.len();
    let mut worst = group.into_iter().next()?;
    if count > 1 {
        let plural = if count == 2 { "" } else { "s" };
        worst.title += &format!(" (and {} more partition{plural})", count - 1);
        worst.detail += &format!(
            " The same was found on {count} partitions of this table; the figures are for the \
             worst of them."
        );
        worst.share = share.min(1.0);
        worst.affected_node_ids = found_on;
        // It would name one partition, and the index belongs on the table.
        worst.suggested_index = None;
    }
    Some(worst)
}

/// The Append, the alias its partitions share, and the kind of node.
type TableKey = (usize, String, String);

/// Postgres numbers the aliases of an Append's partitions, so `events e` becomes
/// `e_1`, `e_2` and so on. The branches of a `UNION ALL` keep their own aliases,
/// and so do not match.
fn assign_tables(
    document: &ExplainDocument,
    node: &PlanNode,
    append: Option<usize>,
    tables: &mut HashMap<usize, TableKey>,
) {
    if let (Some(append), Some(base)) = (append, node.partition_alias_base()) {
        for member in document.subtree(node) {
            if member.alias.is_none() || member.id == node.id {
                let key = (append, base.to_string(), member.node_type.clone());
                tables.insert(member.id, key);
            }
        }
    }
    let is_append = matches!(node.kind, NodeKind::Append | NodeKind::MergeAppend);
    for child in document.children(node) {
        let append = if is_append { Some(node.id) } else { append };
        assign_tables(document, child, append, tables);
    }
}
