//! The words and figures a reader gets for a node, and its place in the query.

mod common;

use common::{fixture, fixtures};
use loblolly_engine::analysis::{metrics, node_guide};
use loblolly_engine::sql::{LinkRole, QueryLinks};
use loblolly_engine::{diagnose, parse, ExplainDocument, PlanSummary, Severity};

fn figure(
    document: &ExplainDocument,
    id: usize,
    label: &str,
) -> Option<(String, Option<Severity>)> {
    metrics::metrics(&document.nodes[id], document)
        .into_iter()
        .flat_map(|(_, metrics)| metrics)
        .find(|metric| metric.label == label)
        .map(|metric| (metric.value, metric.severity))
}

fn with_query(plan: &str, query: &str) -> (ExplainDocument, QueryLinks) {
    let document = parse(&format!(r#"[{{"Plan": {plan}}}]"#), Some(query)).unwrap();
    let links = QueryLinks::new(&document, query);
    (document, links)
}

fn linked(links: &QueryLinks, node_id: usize) -> Vec<(&str, LinkRole)> {
    let ranges = links.ranges(node_id).iter();
    ranges
        .map(|link| (&links.query()[link.range.clone()], link.role))
        .collect()
}

#[test]
fn an_estimate_shows_no_measurements() {
    let document = fixture("sample-plan-estimates-only");
    assert!(figure(&document, 0, "Rows expected").is_some());
    for label in ["Time in this node", "Rows produced", "Row estimate"] {
        assert_eq!(figure(&document, 0, label), None, "{label}");
    }
}

#[test]
fn costs_that_were_turned_off_are_not_shown_as_zero() {
    let document = parse(r#"[{"Plan": {"Node Type": "Seq Scan"}}]"#, None).unwrap();
    assert!(metrics::metrics(&document.nodes[0], &document).is_empty());
}

#[test]
fn a_spill_is_marked() {
    let document = parse(
        r#"[{"Plan": {"Node Type": "Sort", "Sort Method": "external merge",
            "Sort Space Used": 2048, "Sort Space Type": "Disk"}}]"#,
        None,
    )
    .unwrap();
    for label in ["Sort method", "Sort space on disk"] {
        let (_, severity) = figure(&document, 0, label).unwrap();
        assert_eq!(severity, Some(Severity::Moderate), "{label}");
    }
}

#[test]
fn a_node_that_a_limit_cut_short_is_not_blamed_on_the_planner() {
    let document = parse(
        r#"[{"Plan": {"Node Type": "Limit", "Plan Rows": 1, "Actual Rows": 1, "Actual Loops": 1,
            "Plans": [{"Node Type": "Seq Scan", "Plan Rows": 9000, "Actual Rows": 1,
                "Actual Loops": 1}]}}]"#,
        None,
    )
    .unwrap();
    let expected = Some(("not comparable here".into(), None));
    assert_eq!(figure(&document, 1, "Row estimate"), expected);
}

#[test]
fn every_node_is_explained() {
    for (name, document) in fixtures() {
        for node in &document.nodes {
            let text = node_guide::explain(node).what_it_is;
            // The one kind in the fixtures that no implementation describes yet.
            let is_unknown = text.contains("does not have a description");
            assert_eq!(
                is_unknown,
                node.node_type == "BitmapAnd",
                "{name}: {}",
                node.node_type
            );
            let is_parallel = text.contains("Several worker processes run this");
            assert_eq!(is_parallel, node.parallel_aware, "{name}");
        }
    }
}

#[test]
fn a_summary_tells_the_whole_story() {
    let document = fixture("sample-plan-limit");
    let summary = PlanSummary::new(&document, &diagnose(&document));
    assert!(summary.paragraphs[0].starts_with("The plan has 12 nodes nested"));
    assert!(summary.paragraphs[1].contains("of the plan's total work"));
}

#[test]
fn a_scan_is_linked_to_its_own_side_of_a_self_join() {
    let query = "SELECT 1 FROM emp a JOIN emp b ON a.boss = b.id";
    let (_, links) = with_query(
        r#"{"Node Type": "Hash Join", "Hash Cond": "(a.boss = b.id)", "Plans": [
            {"Node Type": "Seq Scan", "Relation Name": "emp", "Alias": "a"},
            {"Node Type": "Seq Scan", "Relation Name": "emp", "Alias": "b"}]}"#,
        query,
    );
    let condition = LinkRole::Condition;
    assert_eq!(
        linked(&links, 0),
        [("a.boss", condition), ("b.id", condition)]
    );
    assert_eq!(
        links.ranges(1)[0].range.start,
        query.find("a JOIN").unwrap()
    );
    assert_eq!(links.ranges(2)[0].range.start, query.find("b ON").unwrap());
}

#[test]
fn casts_and_keywords_are_not_taken_for_columns() {
    // Not the column called text, nor the word in the comment. é is two bytes.
    let query = "SELECT é, text FROM t WHERE status = 'new' -- status";
    let (_, links) = with_query(
        r#"{"Node Type": "Seq Scan", "Relation Name": "t", "Alias": "t",
            "Filter": "((status)::text = 'new'::text)", "Output": ["é"]}"#,
        query,
    );
    assert_eq!(
        linked(&links, 0),
        [
            ("é", LinkRole::Output),
            ("t", LinkRole::Relation),
            ("status", LinkRole::Condition),
            ("'new'", LinkRole::Condition),
        ]
    );
}

#[test]
fn a_query_that_is_not_the_plans_links_nothing() {
    for query in ["", "SELECT 1", "((("] {
        let (_, links) = with_query(
            r#"{"Node Type": "Seq Scan", "Relation Name": "t", "Alias": "t"}"#,
            query,
        );
        assert!(links.ranges(0).is_empty(), "{query}");
    }
}

#[test]
fn every_figure_is_explained_and_nothing_reported_is_lost() {
    for (name, document) in fixtures() {
        for node in &document.nodes {
            for (_, figures) in metrics::metrics(node, &document) {
                for figure in figures {
                    assert!(!figure.explanation.is_empty(), "{name}: {}", figure.label);
                }
            }
            let others = metrics::other_fields(node);
            assert!(others.iter().all(|(key, _)| *key != "Node Type"), "{name}");
        }
    }
    let odd = parse(
        r#"{"Plan": {"Node Type": "Seq Scan", "Brand New": [1, "a"]}}"#,
        None,
    );
    let odd = odd.unwrap();
    let fields = metrics::other_fields(&odd.nodes[0]);
    assert_eq!(fields, [("Brand New", "1, a".to_string())]);
}

#[test]
fn a_place_in_the_query_leads_to_the_node_that_reads_that_table() {
    let query = "SELECT o.id FROM orders o";
    let (_, links) = with_query(
        r#"{"Node Type": "Limit", "Output": ["o.id"], "Plans": [
            {"Node Type": "Seq Scan", "Relation Name": "orders", "Alias": "o"}]}"#,
        query,
    );
    let at = |text: &str| {
        links
            .nodes_at(query.find(text).unwrap())
            .collect::<Vec<_>>()
    };
    assert_eq!(at("o.id"), [1]);
    assert_eq!(at("id"), [] as [usize; 0], "a column is not one node's");
    assert_eq!(at("FROM"), [] as [usize; 0]);
    assert_eq!(links.linked_nodes(), 2);
}
