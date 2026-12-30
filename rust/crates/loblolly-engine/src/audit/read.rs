//! Reading a JSON report back.

use super::write::VERSION;
use super::{FindingReport, QueryReport};
use crate::analysis::diagnostic::Severity;
use crate::model::json::{get_number, get_text, Object};
use crate::model::parser;
use serde_json::Value;

/// Whether a text is one of these reports, and not a plan.
pub fn is_audit(text: &str) -> bool {
    matches!(parser::read(text), Ok(Value::Object(file)) if file.contains_key("loblolly"))
}

pub fn read(text: &str) -> Result<Vec<QueryReport>, String> {
    let file = match parser::read(text) {
        Ok(Value::Object(file)) if file.contains_key("loblolly") => file,
        _ => return Err("It is not a report written with --json.".into()),
    };
    if get_number(&file, "loblolly") != Some(VERSION) {
        return Err("It was written by a version of loblolly with another format.".into());
    }
    if !file.contains_key("queries") {
        return Err("It has no queries in it.".into());
    }
    Ok(queries(&file, "queries"))
}

fn objects<'a>(object: &'a Object, key: &str) -> impl Iterator<Item = &'a Object> {
    let items = object.get(key).and_then(Value::as_array);
    items.into_iter().flatten().filter_map(Value::as_object)
}

fn queries(object: &Object, key: &str) -> Vec<QueryReport> {
    objects(object, key)
        .map(|query| QueryReport {
            name: get_text(query, "name").unwrap_or_default(),
            query: get_text(query, "query"),
            error: get_text(query, "error"),
            planning_ms: get_number(query, "planningMs"),
            execution_ms: get_number(query, "executionMs"),
            pages: get_number(query, "pages"),
            pages_read: get_number(query, "pagesRead"),
            rows: get_number(query, "rows"),
            calls: get_number(query, "calls").unwrap_or(1.0),
            findings: objects(query, "findings").map(finding).collect(),
            nested: queries(query, "nested"),
        })
        .collect()
}

fn finding(object: &Object) -> FindingReport {
    // In the order they are written in, which reading them into a map has lost.
    const NUMBERS: [&str; 13] = [
        "share",
        "selfMs",
        "pages",
        "planRows",
        "actualRows",
        "loops",
        "totalRows",
        "totalRowsRemoved",
        "estimateFactor",
        "planningMs",
        "executionMs",
        "triggerMs",
        "jitMs",
    ];
    let numbers = object.get("numbers").and_then(Value::as_object);
    let number = |name: &&str| Some((name.to_string(), get_number(numbers?, name)?));
    let severity = get_text(object, "severity").and_then(|name| Severity::named(&name));
    FindingReport {
        rule: get_text(object, "rule").unwrap_or_default(),
        severity: severity.unwrap_or(Severity::Info),
        title: get_text(object, "title").unwrap_or_default(),
        detail: get_text(object, "detail").unwrap_or_default(),
        recommendation: get_text(object, "recommendation"),
        index: get_text(object, "index"),
        node_id: get_number(object, "nodeId"),
        node: get_text(object, "node"),
        table: get_text(object, "table"),
        numbers: NUMBERS.iter().filter_map(number).collect(),
    }
}
