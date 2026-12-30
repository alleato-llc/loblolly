//! Many plans at once: a short report on each, what to look at first, and what
//! changed since the last time.
//!
//! The reports are plain data. They are written as JSON for other programs, and read
//! back to be compared with a later run.

mod comparison;
mod read;
mod write;

pub use comparison::{Comparison, Pair};
pub use read::{is_audit, read};
pub use write::{foreign_keys_json, json};

use crate::analysis::diagnostic::{Diagnostic, RuleId, Severity};
use crate::analysis::rule_settings::RuleSettings;
use crate::model::document::ExplainDocument;
use crate::model::node::PlanNode;
use crate::model::parser::parse;
use crate::{diagnose, Plan};
use std::cmp::Ordering;

/// What came of one query.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct QueryReport {
    pub name: String,
    pub query: Option<String>,
    /// Why there is no plan. The rest is then empty.
    pub error: Option<String>,
    pub planning_ms: Option<f64>,
    pub execution_ms: Option<f64>,
    /// Pages touched, in the cache or not, and temporary ones. Unlike time it hardly
    /// changes from one run to the next. None when the plan does not say.
    pub pages: Option<f64>,
    /// Those of them that were not in the cache.
    pub pages_read: Option<f64>,
    pub rows: Option<f64>,
    /// How often a statement inside a function ran. The figures are for all of them.
    pub calls: f64,
    pub findings: Vec<FindingReport>,
    /// The statements that functions ran on the query's behalf.
    pub nested: Vec<QueryReport>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct FindingReport {
    pub rule: String,
    pub severity: Severity,
    pub title: String,
    pub detail: String,
    pub recommendation: Option<String>,
    pub index: Option<String>,
    pub node_id: Option<f64>,
    pub node: Option<String>,
    pub table: Option<String>,
    /// What was measured, by name.
    pub numbers: Vec<(String, f64)>,
}

/// What a list of reports goes by, the most of it first.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Order {
    /// The worst finding, then pages, then time.
    #[default]
    Severity,
    Pages,
    Time,
}

impl QueryReport {
    pub fn new(name: &str, document: &ExplainDocument, findings: &[Diagnostic]) -> Self {
        let root = document.root();
        let buffers = root.metrics.buffers;
        let has_buffers = document.has_actuals() && root.raw.contains_key("Shared Hit Blocks");
        let count = |blocks: i64| has_buffers.then_some(blocks as f64);
        Self {
            name: name.into(),
            query: document.query_text.clone(),
            error: None,
            planning_ms: document.planning_time,
            execution_ms: document.total_time(),
            pages: count(
                buffers.shared_hit
                    + buffers.local_hit
                    + buffers.total_read()
                    + buffers.total_temp(),
            ),
            pages_read: count(buffers.total_read()),
            rows: root.metrics.total_actual_rows,
            calls: 1.0,
            findings: findings
                .iter()
                .map(|finding| FindingReport::new(finding, document))
                .collect(),
            nested: Vec::new(),
        }
    }

    pub fn of(name: &str, plan: &Plan) -> Self {
        Self::new(name, &plan.document, &plan.findings)
    }

    pub fn failed(name: &str, query: Option<&str>, error: &str) -> Self {
        Self {
            name: name.into(),
            query: query.map(Into::into),
            error: Some(error.into()),
            calls: 1.0,
            ..Self::default()
        }
    }

    /// The worst that was found, here or in a statement inside a function. A hotspot
    /// has no say: every plan has one.
    pub fn severity(&self) -> Option<Severity> {
        let own = self.findings.iter().filter(|finding| finding.is_problem());
        let nested = self.nested.iter().filter_map(Self::severity);
        own.map(|finding| finding.severity).chain(nested).max()
    }

    /// Whether anything is at least this bad.
    pub fn reaches(&self, threshold: Severity) -> bool {
        self.severity().is_some_and(|worst| worst >= threshold)
    }
}

impl FindingReport {
    fn new(finding: &Diagnostic, document: &ExplainDocument) -> Self {
        let node = finding.node_id.map(|id| &document.nodes[id]);
        Self {
            rule: finding.rule.name().into(),
            severity: finding.severity,
            title: finding.title.clone(),
            detail: finding.detail.clone(),
            recommendation: finding.recommendation.clone(),
            index: finding.suggested_index.clone(),
            node_id: node.map(|node| node.id as f64),
            node: node.map(PlanNode::title),
            table: node.and_then(PlanNode::qualified_relation),
            numbers: numbers(finding, node, document),
        }
    }

    /// Whether it is about something wrong, and not only about where the work is.
    pub fn is_problem(&self) -> bool {
        self.rule != RuleId::Hotspot.name()
    }
}

/// The figures behind a finding. Rows are for one loop where a plan has them so, and
/// totals where the name says that they are.
fn numbers(
    finding: &Diagnostic,
    node: Option<&PlanNode>,
    document: &ExplainDocument,
) -> Vec<(String, f64)> {
    let mut numbers = vec![("share", Some(finding.share))];
    if let Some(node) = node {
        let metrics = &node.metrics;
        let removed = [
            metrics.rows_removed_by_filter,
            metrics.rows_removed_by_join_filter,
            metrics.rows_removed_by_index_recheck,
        ];
        let removed = removed.into_iter().flatten().reduce(|a, b| a + b);
        let own = metrics.exclusive_buffers;
        let pages = own.shared_hit + own.local_hit + own.total_read() + own.total_temp();
        let has_buffers = node.raw.contains_key("Shared Hit Blocks");
        numbers.extend([
            ("selfMs", metrics.exclusive_time),
            ("pages", has_buffers.then_some(pages as f64)),
            ("planRows", Some(metrics.plan_rows)),
            ("actualRows", metrics.actual_rows),
            ("loops", Some(metrics.actual_loops)),
            ("totalRows", metrics.total_actual_rows),
            ("totalRowsRemoved", metrics.across_loops(removed)),
            ("estimateFactor", metrics.estimation_factor),
        ]);
    } else {
        let triggers = document.triggers.iter().map(|trigger| trigger.time).sum();
        let jit = document.jit_timing().map(|(time, _)| time);
        numbers.extend([
            ("planningMs", document.planning_time),
            ("executionMs", document.execution_time),
            (
                "triggerMs",
                (finding.rule == RuleId::TriggerOverhead).then_some(triggers),
            ),
            ("jitMs", jit.filter(|_| finding.rule == RuleId::JitOverhead)),
        ]);
    }
    numbers
        .into_iter()
        .filter_map(|(name, value)| Some((name.into(), value?)))
        .collect()
}

/// The most of it first. Queries that failed come last: there is nothing to rank
/// them by.
pub fn sort(reports: &mut [QueryReport], order: Order) {
    let most = |a: Option<f64>, b: Option<f64>| b.unwrap_or(-1.0).total_cmp(&a.unwrap_or(-1.0));
    reports.sort_by(|a, b| {
        let severity = b.severity().cmp(&a.severity());
        let pages = most(a.pages, b.pages);
        let time = most(a.execution_ms, b.execution_ms);
        let ranked = match order {
            Order::Severity => severity.then(pages).then(time),
            Order::Pages => pages.then(time).then(severity),
            Order::Time => time.then(pages).then(severity),
        };
        let failed = a.error.is_some().cmp(&b.error.is_some());
        match failed {
            Ordering::Equal => ranked,
            _ => failed,
        }
    });
}

/// Reports on the statements that functions ran, from the messages `auto_explain`
/// sent about them. One for each different statement, the one that took longest
/// altogether first; its findings are those of its slowest run.
pub fn nested(messages: &[String], rules: &RuleSettings) -> Vec<QueryReport> {
    let mut found: Vec<(f64, QueryReport)> = Vec::new();
    for message in messages {
        let Some(at) = message
            .find('{')
            .filter(|_| message.starts_with("duration: "))
        else {
            continue;
        };
        let Ok(mut document) = parse(&message[at..], None) else {
            continue;
        };
        let query = document.query_text.clone().unwrap_or_default();
        // The statement being explained is reported too, and is the main plan.
        if query.starts_with("EXPLAIN (") || query.starts_with("PREPARE loblolly_") {
            continue;
        }
        document.rules = rules.clone();
        let name = one_line(&query);
        let report = QueryReport::new(&name, &document, &diagnose(&document));
        let time = report.execution_ms.unwrap_or(0.0);
        let Some((slowest, known)) = found.iter_mut().find(|(_, it)| it.query == report.query)
        else {
            found.push((time, report));
            continue;
        };
        let add = |a: Option<f64>, b: Option<f64>| match (a, b) {
            (Some(a), Some(b)) => Some(a + b),
            _ => a.or(b),
        };
        known.calls += 1.0;
        known.execution_ms = add(known.execution_ms, report.execution_ms);
        known.pages = add(known.pages, report.pages);
        known.pages_read = add(known.pages_read, report.pages_read);
        known.rows = add(known.rows, report.rows);
        if time > *slowest {
            *slowest = time;
            known.findings = report.findings;
        }
    }
    let mut reports: Vec<QueryReport> = found.into_iter().map(|(_, report)| report).collect();
    sort(&mut reports, Order::Time);
    reports
}

/// The start of a statement, to know it by.
fn one_line(sql: &str) -> String {
    let words: Vec<&str> = sql
        .split([' ', '\t', '\r', '\n'])
        .filter(|word| !word.is_empty())
        .collect();
    let text = words.join(" ");
    if text.chars().count() <= 80 {
        return text;
    }
    text.chars().take(79).chain(['…']).collect()
}
