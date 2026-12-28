//! Where a plan's nodes are drawn, and saving a plan with its query.

mod common;

use common::{fixture, fixtures};
use loblolly_engine::archive::{archive, suggested_filename};
use loblolly_engine::layout::{PlanLayout, NODE_HEIGHT, NODE_WIDTH};
use loblolly_engine::sql::may_change_data;
use loblolly_engine::{parse, ParseError};

#[test]
fn nodes_never_overlap_and_stay_on_the_diagram() {
    for (name, document) in fixtures() {
        let layout = PlanLayout::new(&document);
        for (id, &(x, y)) in layout.corners.iter().enumerate() {
            assert!(x >= 0.0 && x + NODE_WIDTH <= layout.width, "{name} {id}");
            assert!(y >= 0.0 && y + NODE_HEIGHT <= layout.height, "{name} {id}");
            for &(other_x, other_y) in &layout.corners[id + 1..] {
                let apart = (x - other_x).abs() >= NODE_WIDTH || (y - other_y).abs() >= NODE_HEIGHT;
                assert!(apart, "{name} {id}");
            }
        }
    }
}

#[test]
fn a_parent_is_over_the_middle_of_its_children_and_above_them() {
    let document = fixture("sample-plan-misestimate");
    let layout = PlanLayout::new(&document);
    let join = document.nodes.iter().find(|n| n.children.len() == 2);
    let join = join.unwrap();
    let (x, y) = layout.corners[join.id];
    let [left, right] = [0, 1].map(|index| layout.corners[join.children[index]]);
    assert!(left.0 < x && x < right.0);
    assert!(left.1 > y + NODE_HEIGHT);
}

#[test]
fn every_node_but_the_top_has_a_flow_and_the_widest_weighs_one() {
    for (name, document) in fixtures() {
        let flows = PlanLayout::new(&document).flows;
        assert_eq!(flows.len(), document.nodes.len() - 1, "{name}");
        let most = flows.iter().map(|flow| flow.weight).fold(0.0, f64::max);
        assert!(flows.is_empty() || most == 1.0 || most == 0.0, "{name}");
    }
    let subplans = PlanLayout::new(&fixture("rule-scalar-initplan")).flows;
    assert!(subplans.iter().any(|flow| flow.is_subplan));
}

#[test]
fn a_plan_that_moved_no_rows_has_no_weight() {
    let plan = r#"{"Plan": {"Node Type": "Limit", "Actual Rows": 0, "Actual Loops": 1,
        "Plans": [{"Node Type": "Seq Scan", "Actual Rows": 0, "Actual Loops": 1}]}}"#;
    let layout = PlanLayout::new(&parse(plan, None).unwrap());
    assert_eq!(layout.flows[0].weight, 0.0);
}

#[test]
fn a_saved_plan_brings_its_query_back() {
    let plan = r#"[{"Plan": {"Node Type": "Seq Scan"}}]"#;
    let saved = archive(plan, "SELECT 'ü' FROM t").unwrap();
    let opened = parse(&saved, None).unwrap();
    assert_eq!(opened.query_text.as_deref(), Some("SELECT 'ü' FROM t"));
    // The one it came with counts, not what is in the editor by now.
    let again = parse(&archive(&saved, "SELECT 2").unwrap(), None).unwrap();
    assert_eq!(again.query_text, opened.query_text);
    // The bare object some tools write.
    let bare = archive(r#"{"Plan": {"Node Type": "Seq Scan"}}"#, "SELECT 1").unwrap();
    assert!(bare.starts_with('{'));
    assert!(parse(&bare, None).unwrap().query_text.is_some());
    assert!(matches!(archive("no", ""), Err(ParseError::NotJson(_))));
}

#[test]
fn a_file_is_named_after_the_table_that_took_longest() {
    let name = suggested_filename(&fixture("sample-plan-misestimate"));
    assert!(
        name.starts_with("shop-") && name.ends_with("-plan.json"),
        "{name}"
    );
    let unknown = parse(r#"{"Plan": {"Node Type": "Foo Bar"}}"#, None).unwrap();
    assert_eq!(suggested_filename(&unknown), "foo-bar-plan.json");
}

#[test]
fn statements_that_write_are_told_from_those_that_read() {
    for sql in [
        "delete from t",
        "EXPLAIN ANALYZE UPDATE t SET a = 1",
        "with gone as (delete from t returning *) select * from gone",
        "select * into copy from t",
        "vacuum",
    ] {
        assert!(may_change_data(sql), "{sql}");
    }
    for sql in [
        "",
        "-- delete\nselect 1",
        "(select 1)",
        "select 'into', \"into\" from t",
        "with a as (select 1) select * from a",
        "show work_mem",
    ] {
        assert!(!may_change_data(sql), "{sql}");
    }
}
