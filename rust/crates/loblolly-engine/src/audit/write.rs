//! The JSON report. Its format is in `docs/ARCHITECTURE.md`.
//!
//! Written by hand and not by a library: the implementations have to agree on every
//! byte, and libraries differ in how they write a number.

use super::{Comparison, FindingReport, QueryReport};
use crate::model::foreign_key::ForeignKey;

/// Raised when a program that reads the report would have to change.
pub(super) const VERSION: f64 = 1.0;

enum Json {
    Null,
    Number(f64),
    Text(String),
    List(Vec<Json>),
    Object(Vec<(String, Json)>),
}

pub fn json(reports: &[QueryReport], comparison: Option<&Comparison>) -> String {
    let mut fields = vec![
        ("loblolly", Json::Number(VERSION)),
        ("queries", Json::List(reports.iter().map(query).collect())),
    ];
    if let Some(comparison) = comparison {
        fields.push(("comparison", compared(comparison)));
    }
    document(fields)
}

pub fn foreign_keys_json(keys: &[ForeignKey]) -> String {
    let keys = keys.iter().map(|key| {
        object(vec![
            ("name", text(&key.name)),
            ("table", text(&key.table)),
            (
                "columns",
                Json::List(key.columns.iter().map(|name| text(name)).collect()),
            ),
            ("references", text(&key.references)),
            ("rows", number(key.rows)),
            ("index", text(&key.index())),
        ])
    });
    document(vec![
        ("loblolly", Json::Number(VERSION)),
        ("unindexedForeignKeys", Json::List(keys.collect())),
    ])
}

fn query(report: &QueryReport) -> Json {
    let severity = report.severity().map(|severity| severity.name().into());
    object(vec![
        ("name", text(&report.name)),
        ("query", optional(&report.query)),
        ("error", optional(&report.error)),
        ("severity", optional(&severity)),
        ("planningMs", number(report.planning_ms)),
        ("executionMs", number(report.execution_ms)),
        ("pages", number(report.pages)),
        ("pagesRead", number(report.pages_read)),
        ("rows", number(report.rows)),
        ("calls", Json::Number(report.calls)),
        ("findings", findings(&report.findings)),
        (
            "nested",
            Json::List(report.nested.iter().map(query).collect()),
        ),
    ])
}

fn findings(findings: &[FindingReport]) -> Json {
    let finding = |finding: &FindingReport| {
        let numbers = finding.numbers.iter();
        object(vec![
            ("rule", text(&finding.rule)),
            ("severity", text(finding.severity.name())),
            ("title", text(&finding.title)),
            ("detail", text(&finding.detail)),
            ("recommendation", optional(&finding.recommendation)),
            ("index", optional(&finding.index)),
            ("nodeId", number(finding.node_id)),
            ("node", optional(&finding.node)),
            ("table", optional(&finding.table)),
            (
                "numbers",
                Json::Object(
                    numbers
                        .map(|(name, value)| (name.clone(), Json::Number(*value)))
                        .collect(),
                ),
            ),
        ])
    };
    Json::List(findings.iter().map(finding).collect())
}

fn compared(comparison: &Comparison) -> Json {
    let names = |names: &[String]| Json::List(names.iter().map(|name| text(name)).collect());
    let sides = |before, after| object(vec![("before", number(before)), ("after", number(after))]);
    let pairs = comparison.pairs.iter().map(|pair| {
        let (before, after) = (&pair.before, &pair.after);
        object(vec![
            ("name", text(&after.name)),
            ("pages", sides(before.pages, after.pages)),
            (
                "executionMs",
                sides(before.execution_ms, after.execution_ms),
            ),
            ("fixed", findings(&pair.fixed)),
            ("added", findings(&pair.added)),
        ])
    });
    object(vec![
        ("queries", Json::List(pairs.collect())),
        ("onlyBefore", names(&comparison.gone)),
        ("onlyAfter", names(&comparison.new)),
    ])
}

fn text(text: &str) -> Json {
    Json::Text(text.into())
}

fn optional(value: &Option<String>) -> Json {
    value.as_deref().map_or(Json::Null, text)
}

fn number(value: Option<f64>) -> Json {
    value.map_or(Json::Null, Json::Number)
}

fn object(fields: Vec<(&str, Json)>) -> Json {
    let fields = fields.into_iter();
    Json::Object(fields.map(|(name, value)| (name.into(), value)).collect())
}

fn document(fields: Vec<(&str, Json)>) -> String {
    let mut output = String::new();
    write(&object(fields), 0, &mut output);
    output
}

fn write(value: &Json, depth: usize, output: &mut String) {
    let line = |depth: usize, output: &mut String| {
        output.push('\n');
        output.push_str(&"  ".repeat(depth));
    };
    match value {
        Json::Null => output.push_str("null"),
        Json::Number(number) => output.push_str(&written(*number)),
        Json::Text(text) => write_text(text, output),
        Json::List(items) if items.is_empty() => output.push_str("[]"),
        Json::Object(fields) if fields.is_empty() => output.push_str("{}"),
        Json::List(items) => {
            output.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    output.push(',');
                }
                line(depth + 1, output);
                write(item, depth + 1, output);
            }
            line(depth, output);
            output.push(']');
        }
        Json::Object(fields) => {
            output.push('{');
            for (index, (name, value)) in fields.iter().enumerate() {
                if index > 0 {
                    output.push(',');
                }
                line(depth + 1, output);
                write_text(name, output);
                output.push_str(": ");
                write(value, depth + 1, output);
            }
            line(depth, output);
            output.push('}');
        }
    }
}

/// Four decimals at most, and none that are zeros. JSON has no infinity.
fn written(number: f64) -> String {
    if !number.is_finite() {
        return "null".into();
    }
    let text = format!("{number:.4}");
    match text.trim_end_matches('0').trim_end_matches('.') {
        "-0" => "0".into(),
        text => text.into(),
    }
}

/// Control characters are escaped, the ones above ASCII too: a query is somebody
/// else's text, and this may be printed on a terminal.
fn write_text(text: &str, output: &mut String) {
    output.push('"');
    for character in text.chars() {
        match character {
            '"' => output.push_str("\\\""),
            '\\' => output.push_str("\\\\"),
            '\n' => output.push_str("\\n"),
            '\r' => output.push_str("\\r"),
            '\t' => output.push_str("\\t"),
            c if c.is_control() => output.push_str(&format!("\\u{:04x}", c as u32)),
            c => output.push(c),
        }
    }
    output.push('"');
}
