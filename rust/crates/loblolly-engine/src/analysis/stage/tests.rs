use super::*;

#[test]
fn a_stage_ends_at_every_blocking_node_and_no_other() {
    for name in [
        "Sort",
        "Hash",
        "SetOp",
        "Aggregate",
        "HashAggregate",
        "GroupAggregate",
        "Materialize",
        "WindowAgg",
        "Recursive Union",
        "Incremental Sort",
        "Merge Join",
        "Seq Scan",
        "Limit",
    ] {
        let kind = NodeKind::new(name, None);
        assert_eq!(blocking(kind).is_some(), kind.is_blocking(), "{name}");
    }
}
