//! The facts `docs/ARCHITECTURE.md` says a port must get right.

mod common;
use common::{fixture, fixtures, node, plan};
use loblolly_engine::{
    parse, Ending, NodeKind, ParseError, PlanNode, QueryPipeline, ServerNotice, ServerStatistics,
};
use std::collections::HashSet;

fn own_time(node: &PlanNode) -> f64 {
    node.metrics.exclusive_time.unwrap_or(0.0)
}

#[test]
fn exclusive_times_of_a_serial_plan_add_up_to_its_total() {
    for name in [
        "rule-cte",
        "rule-scalar-initplan",
        "rule-looped-seqscan",
        "rule-partition-discard",
    ] {
        let document = fixture(name);
        let total = document.root().metrics.inclusive_time.unwrap();
        let off = (document.total_work - total).abs() / total;
        assert!(
            off < 0.02,
            "{name}: {} against {total}",
            document.total_work
        );
    }
}

#[test]
fn an_init_plans_time_is_taken_from_whoever_asked_for_it() {
    let document = fixture("rule-cte");
    let scan = document
        .nodes
        .iter()
        .find(|n| n.kind == NodeKind::CteScan)
        .unwrap();
    let cte = document
        .nodes
        .iter()
        .find(|n| n.defined_cte_name() == Some("recent"))
        .unwrap();
    assert!(own_time(scan) < cte.metrics.inclusive_time.unwrap() / 2.0);

    let document = fixture("rule-scalar-initplan");
    let consumer = document
        .nodes
        .iter()
        .find(|n| n.alias.as_deref() == Some("p"))
        .unwrap();
    assert!(consumer.metrics.inclusive_time.unwrap() > 80.0);
    assert!(own_time(consumer) < 10.0);
}

#[test]
fn there_is_no_estimate_to_judge_where_nothing_was_counted() {
    let document = fixture("rule-never-executed");
    let mut idle = document
        .nodes
        .iter()
        .filter(|n| !n.metrics.was_executed())
        .peekable();
    assert!(idle.peek().is_some());
    assert!(idle.all(|node| node.metrics.estimation_factor.is_none()));

    let document = fixture("rule-bitmapand");
    let and = document
        .nodes
        .iter()
        .find(|n| n.node_type == "BitmapAnd")
        .unwrap();
    assert!(and.metrics.plan_rows > 100.0);
    assert_eq!(and.metrics.estimation_factor, None);
}

#[test]
fn a_limit_reaches_down_to_the_first_blocking_node() {
    let short = |between: &str| {
        let scan = node("Seq Scan", r#""Plan Rows": 100000"#);
        let middle = node(
            between,
            &format!(r#""Plan Rows": 100000, "Plans": [{scan}]"#),
        );
        let document = plan(&node("Limit", &format!(r#""Plans": [{middle}]"#)), "");
        // Whether the estimate is held against the node, and against the scan.
        [1, 2].map(|id: usize| document.estimate_severity(&document.nodes[id]).is_some())
    };
    assert_eq!(short("Sort"), [false, true]);
    assert_eq!(short("Materialize"), [false, false]);
    assert_eq!(short("WindowAgg"), [false, false]);
}

#[test]
fn a_limit_scales_down_the_cost_beneath_it() {
    let scan = node("Index Scan", r#""Total Cost": 1000"#);
    let limit = node("Limit", &format!(r#""Total Cost": 10, "Plans": [{scan}]"#));
    let join = node(
        "Hash Join",
        &format!(r#""Total Cost": 110, "Plans": [{limit}]"#),
    );
    let document = plan(&join, "");
    assert!((document.cost_share(&document.nodes[2]) - 10.0 / 110.0).abs() < 1e-9);
}

#[test]
fn processes_and_repeats_are_told_apart() {
    let document = fixture("rule-parallel-nestedloop");
    let named = |alias| {
        document
            .nodes
            .iter()
            .find(|n| n.alias.as_deref() == Some(alias))
            .unwrap()
    };
    assert!(document.loops_count_processes(named("oi")));
    assert!(!document.loops_count_processes(named("p")));
}

#[test]
fn only_a_real_share_draws_attention() {
    let trivial = |time: f64| {
        let child = node("Seq Scan", &format!(r#""Actual Total Time": {time}"#));
        let top = node(
            "Limit",
            &format!(r#""Actual Total Time": 100, "Plans": [{child}]"#),
        );
        let document = plan(&top, "");
        document.is_trivial(&document.nodes[1])
    };
    assert!(trivial(0.99));
    assert!(!trivial(1.0));
}

// --- Stages ---

#[test]
fn stages_come_in_the_order_they_finish() {
    let stages = fixture("sample-plan-limit").stages();
    let titles: Vec<_> = stages.iter().map(|stage| stage.title.as_str()).collect();
    assert_eq!(
        titles,
        [
            "Build a hash table of shop.products",
            "Build a hash table of shop.orders",
            "Join and group the rows",
            "Group the rows",
            "Sort the rows",
            "Return the rows",
        ]
    );
    let feeds: Vec<_> = stages.iter().map(|stage| stage.feeds).collect();
    assert_eq!(feeds, [Some(3), Some(3), Some(4), Some(5), Some(6), None]);
    // Three processes each ran the parallel part once, which is not a repeat.
    assert!(stages.iter().all(|stage| stage.repeats.is_none()));
}

#[test]
fn every_node_is_in_exactly_one_stage() {
    let mut endings = HashSet::new();
    for (name, document) in fixtures() {
        let stages = document.stages();
        let mut ids: Vec<_> = stages
            .iter()
            .flat_map(|stage| stage.node_ids.clone())
            .collect();
        ids.sort_unstable();
        assert_eq!(ids, (0..document.nodes.len()).collect::<Vec<_>>(), "{name}");

        let work: f64 = stages.iter().filter_map(|stage| stage.work).sum();
        assert!((work - document.total_work).abs() < 0.001, "{name}");
        let (last, rest) = stages.split_last().unwrap();
        assert_eq!((last.head_id, last.feeds), (0, None), "{name}");
        assert!(
            rest.iter().all(|stage| stage.feeds > Some(stage.number)),
            "{name}"
        );
        endings.extend(stages.iter().map(|stage| stage.ending));
    }
    for ending in [
        Ending::Cte,
        Ending::InitPlan,
        Ending::Bitmap,
        Ending::HashTable,
        Ending::Sort,
    ] {
        assert!(endings.contains(&ending), "no fixture has {ending:?}");
    }
}

#[test]
fn a_stage_inside_a_nested_loop_says_how_often_it_ran() {
    let repeated = r#""Parent Relationship": "Inner", "Actual Rows": 1, "Actual Loops": 50"#;
    let scan = node("Seq Scan", r#""Relation Name": "b", "Actual Loops": 50"#);
    let inner = node("Aggregate", &format!(r#"{repeated}, "Plans": [{scan}]"#));
    let outer = node("Seq Scan", r#""Parent Relationship": "Outer""#);
    let stages = plan(
        &node("Nested Loop", &format!(r#""Plans": [{outer}, {inner}]"#)),
        "",
    )
    .stages();
    assert_eq!(stages[0].title, "Aggregate the rows of b");
    assert_eq!(
        (stages[0].repeats, stages[0].rows),
        (Some(50.0), Some(50.0))
    );
    assert_eq!(stages[1].title, "Join and return the rows");
    assert_eq!(stages[1].repeats, None);
}

// --- Pipeline ---

#[test]
fn the_last_message_of_each_kind_is_the_one_that_counts() {
    let notice = |message: &str, elapsed: &str| ServerNotice {
        message: message.into(),
        detail: format!(
            "! system usage stats:\n!\t0.1 s user, 0.1 s system, {elapsed} s elapsed\n\
             !\t[0.2 s user, 0.2 s system total]"
        ),
    };
    let mut notices = vec![
        notice("PARSER STATISTICS", "0.000026"),
        notice("PARSE ANALYSIS STATISTICS", "0.000002"),
        notice("REWRITER STATISTICS", "0.000002"),
        notice("PARSE ANALYSIS STATISTICS", "0.000294"),
    ];
    let ServerStatistics::Measured {
        parse,
        analyse,
        rewrite,
    } = ServerStatistics::from_notices(&notices)
    else {
        panic!("not measured");
    };
    for (time, expected) in [(parse, 0.026), (analyse, 0.294), (rewrite, 0.002)] {
        assert!((time - expected).abs() < 1e-9);
    }

    // Missing is missing, and not zero.
    notices.remove(0);
    let incomplete = ServerStatistics::from_notices(&notices);
    assert!(matches!(incomplete, ServerStatistics::Unavailable(_)));
}

#[test]
fn a_saved_plan_has_two_of_the_five_steps() {
    let document = fixture("sample-plan-limit");
    let pipeline = QueryPipeline::new(&document, &ServerStatistics::NotCollected);
    let known: Vec<_> = pipeline
        .entries
        .iter()
        .map(|(_, time)| time.is_some())
        .collect();
    assert_eq!(known, [false, false, false, true, true]);
}

// --- Reading ---

#[test]
fn what_is_not_a_plan_says_so() {
    let error = |text: &str| parse(text, None).unwrap_err();
    for text in ["", "  ", "Seq Scan on t", "[{\"Plan\": ", "{} {}"] {
        assert!(matches!(error(text), ParseError::NotJson(_)), "{text}");
    }
    assert!(matches!(error("[]"), ParseError::UnexpectedShape(_)));
    assert!(matches!(error("3"), ParseError::UnexpectedShape(_)));
    assert_eq!(error("[{\"Planning Time\": 1}]"), ParseError::MissingPlan);
}

#[test]
fn deep_plans_are_read_and_absurd_ones_refused() {
    let nested = |depth: usize| {
        let open = r#"{"Node Type": "Append", "Plans": ["#.repeat(depth);
        format!(r#"{{"Plan": {open}{}}}"#, "]}".repeat(depth))
    };
    assert_eq!(parse(&nested(200), None).unwrap().nodes.len(), 200);
    assert!(matches!(
        parse(&nested(100_000), None),
        Err(ParseError::NotJson(_))
    ));
}

#[test]
fn a_plan_brings_its_own_query_unless_given_one() {
    let text = format!(
        r#"[{{"Query Text": "SELECT 1", "Plan": {}}}]"#,
        node("Result", "")
    );
    let query = |given| parse(&text, given).unwrap().query_text;
    assert_eq!(query(None).as_deref(), Some("SELECT 1"));
    assert_eq!(query(Some("SELECT 2")).as_deref(), Some("SELECT 2"));
}
