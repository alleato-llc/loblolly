//! The file that says which rules apply, and from where.

mod common;
use common::{finding, node, plan, rule_plan};
use loblolly_engine::{PlanSummary, RuleId, RuleLimit, RuleSettings, Severity};

fn read(text: &str) -> RuleSettings {
    RuleSettings::from_json(text).unwrap()
}

#[test]
fn an_empty_file_changes_nothing() {
    assert_eq!(read("{}"), RuleSettings::default());
    assert_eq!(read("{}").note(), None);
    // Nor does saying what is already so.
    let same = r#"{"off": [], "shortQueryMs": 10, "heapFetches": {"minFetches": 1000}}"#;
    assert_eq!(read(same), RuleSettings::default());
}

#[test]
fn a_changed_limit_leaves_its_neighbor_alone() {
    let rules = read(r#"{"heapFetches": {"minFetches": 5}}"#);
    assert_eq!(rules.limit(RuleLimit::HeapFetches), 5.0);
    assert_eq!(rules.limit(RuleLimit::HeapFetchShare), 0.1);
}

#[test]
fn what_is_not_as_usual_is_said() {
    let rules = read(
        r#"{"off": ["jitOverhead", "diskSort"], "shortQueryMs": 0,
            "tempFiles": {"minMegabytes": 5}, "heapFetches": {"minShare": 0.5}}"#,
    );
    assert_eq!(
        rules.note().unwrap(),
        "Changed limits: tempFiles, heapFetches, shortQueryMs. Turned off: diskSort, jitOverhead."
    );
}

#[test]
fn mistakes_are_not_passed_over() {
    let cases = [
        ("[]", "It has to be a JSON object."),
        (
            r#"{"heapFetch": {}}"#,
            "There is no rule or setting called \"heapFetch\".",
        ),
        (
            r#"{"off": "hotspot"}"#,
            "off has to be a list of rules' names.",
        ),
        (
            r#"{"off": ["hotspot", 1]}"#,
            "off has to be a list of rules' names.",
        ),
        (
            r#"{"off": ["Hotspot"]}"#,
            "There is no rule called \"Hotspot\".",
        ),
        (
            r#"{"shortQueryMs": -1}"#,
            "shortQueryMs has to be a number, 0 or more.",
        ),
        (
            r#"{"shortQueryMs": "5"}"#,
            "shortQueryMs has to be a number, 0 or more.",
        ),
        (
            r#"{"diskSort": {}}"#,
            "diskSort has no limits. It can only be turned off.",
        ),
        (
            r#"{"hotspot": 5}"#,
            "hotspot has to be an object with its limits.",
        ),
        (
            r#"{"hotspot": {"minMS": 5}}"#,
            "hotspot has no limit called \"minMS\". It has minShare and minMs.",
        ),
        (
            r#"{"hotspot": {"minMs": 0}}"#,
            "hotspot.minMs has to be a number above 0.",
        ),
        (
            r#"{"hotspot": {"minMs": true}}"#,
            "hotspot.minMs has to be a number above 0.",
        ),
        (
            r#"{"hotspot": {"minShare": 25}}"#,
            "hotspot.minShare has to be a number above 0 and at most 1.",
        ),
    ];
    for (text, expected) in cases {
        assert_eq!(RuleSettings::from_json(text).unwrap_err(), expected);
    }
    assert!(RuleSettings::from_json("{")
        .unwrap_err()
        .starts_with("It is not valid JSON"));
}

#[test]
fn every_rule_can_be_turned_off() {
    for rule in RuleId::ALL {
        let mut document = rule_plan(rule.name(), "fires");
        document.rules = read(&format!(r#"{{"off": ["{}"]}}"#, rule.name()));
        assert_eq!(finding(&document, rule), None, "{}", rule.name());
    }
}

/// Each limit, set to where it silences the rule on the plan captured for it.
#[test]
fn every_limit_is_the_one_its_rule_goes_by() {
    let cases = [
        ("hotspot", "minShare", "0.99"),
        ("hotspot", "minMs", "1e6"),
        ("rowMisestimate", "minFactor", "1e6"),
        ("rowMisestimate", "minRows", "1e9"),
        ("sequentialScan", "minRows", "1e9"),
        ("sequentialScan", "minDiscardedShare", "1"),
        ("growingScan", "minRows", "1e9"),
        ("growingScan", "minDiscardedShare", "1"),
        ("tempFiles", "minMegabytes", "1e5"),
        ("heapFetches", "minFetches", "1e9"),
        ("nestedLoopBlowup", "minRepeats", "1e9"),
        ("filterDiscard", "minRows", "1e9"),
        ("joinFilterDiscard", "minRows", "1e9"),
        ("ioBound", "minBlocks", "1e9"),
        ("ioBound", "minShare", "0.99"),
        ("memoizeIneffective", "minLookups", "1e9"),
        ("memoizeIneffective", "maxHitShare", "0.01"),
        ("planningDominates", "minMs", "1e6"),
        ("planningDominates", "minExecutionMs", "1e6"),
        ("jitOverhead", "minShare", "0.99"),
    ];
    for (name, key, value) in cases {
        let rule = RuleId::named(name).unwrap();
        let mut document = rule_plan(name, "fires");
        assert!(finding(&document, rule).is_some());
        document.rules = read(&format!(r#"{{"{name}": {{"{key}": {value}}}}}"#));
        assert_eq!(finding(&document, rule), None, "{name}.{key}");
    }
}

/// The other three, which those plans are too far past to be brought under.
#[test]
fn limits_the_captured_plans_do_not_test() {
    let trigger = r#""Execution Time": 100, "Triggers": [
        {"Trigger Name": "audit", "Relation": "t", "Time": 50, "Calls": 1}]"#;
    let fetches = r#""Actual Rows": 10000, "Heap Fetches": 5000"#;
    let removed = r#""Actual Rows": 1000, "Rows Removed by Filter": 19000"#;
    let cases = [
        ("triggerOverhead", "minShare", node("Result", ""), trigger),
        (
            "heapFetches",
            "minShare",
            node("Index Only Scan", fetches),
            "",
        ),
        (
            "filterDiscard",
            "minDiscardedShare",
            node("Index Scan", removed),
            "",
        ),
    ];
    for (name, key, node, around) in cases {
        let rule = RuleId::named(name).unwrap();
        let mut document = plan(&node, around);
        assert!(finding(&document, rule).is_some(), "{name}");
        document.rules = read(&format!(r#"{{"{name}": {{"{key}": 0.99}}}}"#));
        assert_eq!(finding(&document, rule), None, "{name}.{key}");
    }
}

#[test]
fn a_short_query_is_not_told_where_its_time_went() {
    let run = |time: f64, short: &str| {
        let around = format!(
            r#""Execution Time": {time}, "JIT": {{"Functions": 3, "Timing": {{"Total": {time}}}}}"#
        );
        let mut document = plan(&node("Result", ""), &around);
        document.rules = read(short);
        finding(&document, RuleId::JitOverhead).is_some()
    };
    assert!(!run(9.9, "{}"));
    assert!(run(10.0, "{}"));
    assert!(run(9.9, r#"{"shortQueryMs": 0}"#));
    assert!(!run(10.0, r#"{"shortQueryMs": 11}"#));
}

/// The badge, the finding and the prose go by one limit.
#[test]
fn nothing_disagrees_with_the_findings() {
    let mut document = rule_plan("rowMisestimate", "fires");
    let bad = document
        .nodes
        .iter()
        .find(|node| document.estimate_severity(node) == Some(Severity::High))
        .unwrap()
        .id;
    document.rules = read(r#"{"off": ["rowMisestimate"]}"#);
    assert_eq!(document.estimate_severity(&document.nodes[bad]), None);
    let summary = PlanSummary::new(&document, &loblolly_engine::diagnose(&document));
    let prose = summary.paragraphs.join(" ");
    assert!(!prose.contains("estimates are unreliable"), "{prose}");
    // Nor does it vouch for estimates that nobody looked at.
    assert!(!prose.contains("estimates track reality"), "{prose}");
}

/// As the Swift implementation writes it too.
const FILE: &str = r#"{
  "off": ["diskSort", "jitOverhead"],
  "shortQueryMs": 50,
  "hotspot": { "minShare": 0.07, "minMs": 2.5 },
  "heapFetches": { "minFetches": 5000 }
}
"#;

#[test]
fn what_is_written_is_what_is_read() {
    assert_eq!(read(FILE).to_json(), FILE);
    assert_eq!(RuleSettings::default().to_json(), "{}\n");
}

#[test]
fn a_form_takes_percentages_and_refuses_the_rest() {
    let mut rules = RuleSettings::default();
    for rule in RuleId::ALL {
        for limit in RuleLimit::of(rule) {
            // Putting back what a field shows changes nothing.
            rules.enter(limit, &rules.entry(limit)).unwrap();
        }
    }
    rules.enter_short_query(&rules.short_query_entry()).unwrap();
    assert_eq!(rules, RuleSettings::default());

    rules.enter(RuleLimit::HotspotShare, " 7 ").unwrap();
    assert_eq!(rules.limit(RuleLimit::HotspotShare), 0.07);
    assert_eq!(rules.entry(RuleLimit::HotspotShare), "7");
    rules.enter_short_query("0").unwrap();
    for text in ["", "0", "101", "-5", "1,5", "1e1", "inf", "."] {
        let refused = rules.enter(RuleLimit::HotspotShare, text);
        assert!(refused.is_err(), "{text}");
    }
    assert_eq!(rules.limit(RuleLimit::HotspotShare), 0.07);
    assert!(rules.enter_short_query("-1").is_err());
    assert_eq!(rules.short_query(), 0.0);
}
