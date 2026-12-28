//! Every rule fires when it should, and not just short of it.
//!
//! First on plans captured from Postgres, with each rule's problem and without it.
//! Then at the limits, on minimal plans written by hand so that each states the
//! figure it is about.

mod common;
use common::{finding, fixture, fixtures, node, plan, rule_plan};
use loblolly_engine::{diagnose, PlanSummary, RuleId, Severity};

/// Every rule, by its name in `docs/ARCHITECTURE.md`.
const RULES: [(RuleId, &str); 18] = [
    (RuleId::Hotspot, "hotspot"),
    (RuleId::RowMisestimate, "rowMisestimate"),
    (RuleId::SequentialScan, "sequentialScan"),
    (RuleId::DiskSort, "diskSort"),
    (RuleId::HashSpill, "hashSpill"),
    (RuleId::TempFiles, "tempFiles"),
    (RuleId::HeapFetches, "heapFetches"),
    (RuleId::LossyBitmap, "lossyBitmap"),
    (RuleId::NestedLoopBlowup, "nestedLoopBlowup"),
    (RuleId::FilterDiscard, "filterDiscard"),
    (RuleId::JoinFilterDiscard, "joinFilterDiscard"),
    (RuleId::ParallelShortfall, "parallelShortfall"),
    (RuleId::IoBound, "ioBound"),
    (RuleId::MemoizeIneffective, "memoizeIneffective"),
    (RuleId::PlanningDominates, "planningDominates"),
    (RuleId::TriggerOverhead, "triggerOverhead"),
    (RuleId::JitOverhead, "jitOverhead"),
    (RuleId::NoAnalyze, "noAnalyze"),
];

#[test]
fn every_rule_fires_on_the_real_thing_and_not_once_it_is_dealt_with() {
    for (rule, name) in RULES {
        let fires = |state| finding(&rule_plan(name, state), rule).is_some();
        assert!(fires("fires"), "{name} did not fire");
        assert!(!fires("quiet"), "{name} still fires after its remedy");
    }
}

#[test]
fn the_work_mem_advised_for_a_sort_is_enough_for_it() {
    // The quiet plan is the same sort with exactly that much.
    let quiet = rule_plan("diskSort", "quiet");
    let (_, given) = quiet
        .settings
        .iter()
        .find(|(name, _)| name == "work_mem")
        .unwrap();
    let found = finding(&rule_plan("diskSort", "fires"), RuleId::DiskSort).unwrap();
    let advice = found.recommendation.unwrap();
    assert!(
        advice.contains(&format!("work_mem = '{given}'")),
        "{advice}"
    );
}

/// The severity a rule gives a plan of one node, if it fires.
fn severity(rule: RuleId, kind: &str, fields: &str) -> Option<Severity> {
    finding(&plan(&node(kind, fields), ""), rule).map(|finding| finding.severity)
}

#[test]
fn limits_on_a_single_node() {
    use RuleId::*;
    use Severity::*;
    let cases = [
        (
            SequentialScan,
            "Seq Scan",
            r#""Actual Rows": 1000, "Rows Removed by Filter": 9000"#,
            Some(Moderate),
        ),
        (
            SequentialScan,
            "Seq Scan",
            r#""Actual Rows": 1000, "Rows Removed by Filter": 8999"#,
            None,
        ),
        (
            SequentialScan,
            "Seq Scan",
            r#""Actual Rows": 1001, "Rows Removed by Filter": 9000"#,
            None,
        ),
        (
            SequentialScan,
            "Seq Scan",
            r#""Actual Rows": 0, "Rows Removed by Filter": 500000"#,
            Some(High),
        ),
        (
            FilterDiscard,
            "Index Scan",
            r#""Actual Rows": 1000, "Rows Removed by Filter": 10000"#,
            Some(Low),
        ),
        (
            FilterDiscard,
            "Index Scan",
            r#""Actual Rows": 100, "Rows Removed by Filter": 9999"#,
            None,
        ),
        // That one has a rule of its own.
        (
            FilterDiscard,
            "Seq Scan",
            r#""Actual Rows": 1000, "Rows Removed by Filter": 10000"#,
            None,
        ),
        (
            JoinFilterDiscard,
            "Hash Join",
            r#""Rows Removed by Join Filter": 9999"#,
            None,
        ),
        (
            JoinFilterDiscard,
            "Hash Join",
            r#""Rows Removed by Join Filter": 10000"#,
            Some(Low),
        ),
        (
            JoinFilterDiscard,
            "Hash Join",
            r#""Rows Removed by Join Filter": 1000000"#,
            Some(Moderate),
        ),
        (
            RowMisestimate,
            "Sort",
            r#""Plan Rows": 10, "Actual Rows": 99"#,
            None,
        ),
        (
            RowMisestimate,
            "Sort",
            r#""Plan Rows": 10, "Actual Rows": 100"#,
            Some(Moderate),
        ),
        (
            RowMisestimate,
            "Sort",
            r#""Plan Rows": 10, "Actual Rows": 1000"#,
            Some(High),
        ),
        (
            RowMisestimate,
            "Sort",
            r#""Plan Rows": 10, "Actual Rows": 10000"#,
            Some(Critical),
        ),
        // Too many predicted does less harm than too few.
        (
            RowMisestimate,
            "Sort",
            r#""Plan Rows": 10000, "Actual Rows": 1"#,
            Some(Moderate),
        ),
        (
            DiskSort,
            "Sort",
            r#""Sort Method": "quicksort", "Sort Space Used": 60000"#,
            None,
        ),
        (
            DiskSort,
            "Sort",
            r#""Sort Method": "external merge", "Sort Space Used": 49999"#,
            Some(Moderate),
        ),
        (
            DiskSort,
            "Sort",
            r#""Sort Method": "external merge", "Sort Space Used": 50000"#,
            Some(High),
        ),
        (HashSpill, "Hash", r#""Hash Batches": 1"#, None),
        (
            HashSpill,
            "Hash",
            r#""Hash Batches": 2, "Original Hash Batches": 2"#,
            Some(Moderate),
        ),
        (
            HashSpill,
            "Hash",
            r#""Hash Batches": 4, "Original Hash Batches": 2"#,
            Some(High),
        ),
        (
            TempFiles,
            "Materialize",
            r#""Temp Written Blocks": 127"#,
            None,
        ),
        (
            TempFiles,
            "Materialize",
            r#""Temp Written Blocks": 128"#,
            Some(Low),
        ),
        (
            TempFiles,
            "Materialize",
            r#""Temp Written Blocks": 10000"#,
            Some(Moderate),
        ),
        (
            TempFiles,
            "Sort",
            r#""Temp Written Blocks": 128, "Sort Method": "external merge""#,
            None,
        ),
        // Just short of a tenth, and then nearly all of too few.
        (
            HeapFetches,
            "Index Only Scan",
            r#""Actual Rows": 20000, "Heap Fetches": 1999"#,
            None,
        ),
        (
            HeapFetches,
            "Index Only Scan",
            r#""Actual Rows": 1000, "Heap Fetches": 999"#,
            None,
        ),
        (
            HeapFetches,
            "Index Only Scan",
            r#""Actual Rows": 10000, "Heap Fetches": 1000"#,
            Some(Low),
        ),
        (
            HeapFetches,
            "Index Only Scan",
            r#""Actual Rows": 10000, "Heap Fetches": 5000"#,
            Some(Moderate),
        ),
        // A total, where rows are per loop: 1,500 of 40,000.
        (
            HeapFetches,
            "Index Only Scan",
            r#""Heap Fetches": 1500, "Actual Rows": 200, "Actual Loops": 200"#,
            None,
        ),
        (
            LossyBitmap,
            "Bitmap Heap Scan",
            r#""Lossy Heap Blocks": 1, "Rows Removed by Index Recheck": 99999"#,
            Some(Low),
        ),
        (
            LossyBitmap,
            "Bitmap Heap Scan",
            r#""Lossy Heap Blocks": 1, "Rows Removed by Index Recheck": 100000"#,
            Some(Moderate),
        ),
        // A trigram index rechecks every match, however exact the bitmap.
        (
            LossyBitmap,
            "Bitmap Heap Scan",
            r#""Lossy Heap Blocks": 0, "Rows Removed by Index Recheck": 100000"#,
            None,
        ),
        (
            ParallelShortfall,
            "Gather",
            r#""Workers Planned": 2, "Workers Launched": 2"#,
            None,
        ),
        (
            ParallelShortfall,
            "Gather",
            r#""Workers Planned": 2, "Workers Launched": 1"#,
            Some(Low),
        ),
        (
            ParallelShortfall,
            "Gather",
            r#""Workers Planned": 2, "Workers Launched": 0"#,
            Some(Moderate),
        ),
        (
            IoBound,
            "Seq Scan",
            r#""Shared Read Blocks": 1000, "I/O Read Time": 0.29"#,
            None,
        ),
        (
            IoBound,
            "Seq Scan",
            r#""Shared Read Blocks": 1000, "I/O Read Time": 0.3"#,
            Some(Low),
        ),
        (
            IoBound,
            "Seq Scan",
            r#""Shared Read Blocks": 1000, "I/O Read Time": 0.6"#,
            Some(Moderate),
        ),
        (
            IoBound,
            "Seq Scan",
            r#""Shared Read Blocks": 999, "I/O Read Time": 0.6"#,
            None,
        ),
        (
            MemoizeIneffective,
            "Memoize",
            r#""Cache Hits": 499, "Cache Misses": 501"#,
            Some(Low),
        ),
        (
            MemoizeIneffective,
            "Memoize",
            r#""Cache Hits": 500, "Cache Misses": 500"#,
            None,
        ),
        (
            MemoizeIneffective,
            "Memoize",
            r#""Cache Hits": 0, "Cache Misses": 999"#,
            None,
        ),
    ];
    for (rule, kind, fields, expected) in cases {
        assert_eq!(
            severity(rule, kind, fields),
            expected,
            "{rule:?} on {kind} with {fields}"
        );
    }
}

#[test]
fn limits_on_the_whole_run() {
    use RuleId::*;
    use Severity::*;
    let trigger = |time: f64| {
        format!(
            r#""Execution Time": 100, "Triggers": [
            {{"Trigger Name": "audit", "Relation": "t", "Time": {time}, "Calls": 1}}]"#
        )
    };
    let jit = |time: f64| {
        format!(
            r#""Execution Time": 100, "JIT": {{"Functions": 3, "Timing": {{"Total": {time}}}}}"#
        )
    };
    let cases = [
        (
            PlanningDominates,
            r#""Planning Time": 5, "Execution Time": 1"#.to_string(),
            None,
        ),
        (
            PlanningDominates,
            r#""Planning Time": 5.1, "Execution Time": 5.1"#.to_string(),
            None,
        ),
        (
            PlanningDominates,
            r#""Planning Time": 5.1, "Execution Time": 5"#.to_string(),
            Some(Moderate),
        ),
        (TriggerOverhead, trigger(9.9), None),
        (TriggerOverhead, trigger(10.0), Some(Low)),
        (TriggerOverhead, trigger(40.0), Some(Moderate)),
        (JitOverhead, jit(19.9), None),
        (JitOverhead, jit(20.0), Some(Moderate)),
    ];
    for (rule, around, expected) in cases {
        let found = finding(&plan(&node("Result", ""), &around), rule);
        assert_eq!(
            found.map(|f| f.severity),
            expected,
            "{rule:?} with {around}"
        );
    }
}

#[test]
fn a_nested_loop_needs_both_repeats_and_time() {
    let severity = |loops: u32, time: f64| {
        let outer = node(
            "Seq Scan",
            r#""Parent Relationship": "Outer", "Actual Total Time": 10000"#,
        );
        let per_loop = time / f64::from(loops);
        let inner = node(
            "Index Scan",
            &format!(
                r#""Parent Relationship": "Inner", "Actual Loops": {loops}, "Actual Total Time": {per_loop}"#
            ),
        );
        let join = format!(r#""Actual Total Time": 20000, "Plans": [{outer}, {inner}]"#);
        finding(
            &plan(&node("Nested Loop", &join), ""),
            RuleId::NestedLoopBlowup,
        )
        .map(|f| f.severity)
    };
    assert_eq!(severity(9_999, 5_000.0), None);
    assert_eq!(severity(10_000, 99.0), None);
    assert_eq!(severity(10_000, 101.0), Some(Severity::Moderate));
    assert_eq!(severity(100_000, 101.0), Some(Severity::High));
}

#[test]
fn a_hotspot_does_not_condemn_a_plan() {
    let child = node("Seq Scan", r#""Actual Total Time": 2"#);
    let document = plan(
        &node(
            "Aggregate",
            &format!(r#""Actual Total Time": 2.4, "Plans": [{child}]"#),
        ),
        "",
    );
    let findings = diagnose(&document);
    let rules: Vec<_> = findings.iter().map(|finding| finding.rule).collect();
    assert_eq!(rules, [RuleId::Hotspot]);
    assert_eq!(findings[0].severity, Severity::Moderate);
    assert_eq!(
        PlanSummary::new(&document, &findings).verdict_severity,
        Severity::Info
    );
}

#[test]
fn a_healthy_plan_has_no_findings() {
    assert_eq!(
        diagnose(&plan(&node("Index Scan", ""), r#""Execution Time": 1"#)),
        []
    );
}

#[test]
fn a_small_scan_repeated_counts_for_all_of_its_rows() {
    let found = finding(&fixture("rule-looped-seqscan"), RuleId::SequentialScan).unwrap();
    assert!(found.detail.contains("Read 100k rows"), "{}", found.detail);
    assert!(found.detail.contains("over 200 runs"), "{}", found.detail);
}

#[test]
fn a_spilled_hash_is_not_reported_again_as_temporary_files() {
    let document = fixture("rule-hashspill");
    assert!(finding(&document, RuleId::HashSpill).is_some());
    assert!(finding(&document, RuleId::TempFiles).is_none());
}

#[test]
fn one_finding_for_many_partitions() {
    let findings = diagnose(&fixture("rule-partition-discard"));
    let scans: Vec<_> = findings
        .iter()
        .filter(|finding| finding.rule == RuleId::SequentialScan)
        .collect();
    assert_eq!(scans.len(), 1);
    assert!(scans[0].affected_node_ids.len() > 10);
    assert!(scans[0].title.contains("more partitions"));
}

#[test]
fn worst_first_then_by_what_is_at_stake() {
    for (name, document) in fixtures() {
        let findings = diagnose(&document);
        for pair in findings.windows(2) {
            let key = |index: usize| (pair[index].severity, pair[index].share);
            assert!(key(0) >= key(1), "{name}");
        }
    }
}
