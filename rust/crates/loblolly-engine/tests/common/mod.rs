#![allow(dead_code)] // Each test file uses its own part of this.

use loblolly_engine::{diagnose, parse, Diagnostic, ExplainDocument, RuleId};
use std::path::PathBuf;

/// The captured plans, shared with the other implementations.
pub fn fixtures() -> Vec<(String, ExplainDocument)> {
    let directory = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../fixtures/plans");
    let mut paths: Vec<_> = std::fs::read_dir(directory)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| {
            path.extension()
                .is_some_and(|extension| extension == "json")
        })
        .collect();
    paths.sort();
    assert!(!paths.is_empty());
    paths
        .into_iter()
        .map(|path| {
            let text = std::fs::read_to_string(&path).unwrap();
            let name = path.file_stem().unwrap().to_string_lossy().into_owned();
            (name, parse(&text, None).unwrap())
        })
        .collect()
}

pub fn fixture(name: &str) -> ExplainDocument {
    let found = fixtures().into_iter().find(|(other, _)| other == name);
    found
        .unwrap_or_else(|| panic!("no fixture called {name}"))
        .1
}

/// The plan captured for a rule: `fires` with its problem, `quiet` after the remedy.
/// See `scripts/capture_rules.py`.
pub fn rule_plan(rule: &str, state: &str) -> ExplainDocument {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../fixtures/rules")
        .join(format!("{rule}.{state}.json"));
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{path:?}: {e}"));
    parse(&text, None).unwrap()
}

/// One node as JSON: 100 rows in 1 ms unless `fields` says otherwise.
pub fn node(kind: &str, fields: &str) -> String {
    // A key given twice counts as its last value.
    format!(
        r#"{{"Node Type": "{kind}", "Relation Name": "t", "Alias": "t", "Startup Cost": 0,
        "Total Cost": 10, "Plan Rows": 100, "Plan Width": 8, "Actual Startup Time": 0,
        "Actual Total Time": 1, "Actual Rows": 100, "Actual Loops": 1 {}{fields}}}"#,
        if fields.is_empty() { "" } else { "," }
    )
}

pub fn plan(node: &str, around: &str) -> ExplainDocument {
    let comma = if around.is_empty() { "" } else { "," };
    parse(&format!(r#"[{{"Plan": {node}{comma} {around}}}]"#), None).unwrap()
}

pub fn finding(document: &ExplainDocument, rule: RuleId) -> Option<Diagnostic> {
    diagnose(document)
        .into_iter()
        .find(|finding| finding.rule == rule)
}
