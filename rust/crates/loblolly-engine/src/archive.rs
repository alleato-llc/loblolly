//! Saving a plan so that it still means something when it is opened again.
//!
//! Half of what is shown comes from pairing a plan with its query, so the query
//! goes along, under the key `auto_explain` uses. A plan from a server's log opens
//! the same way.

use crate::model::document::ExplainDocument;
use crate::model::json::Object;
use crate::model::parser::{read, ParseError, QUERY_TEXT};
use serde_json::Value;

/// The plan as text to save, with its query in it. A query that is there already
/// stays: it is the one the plan came from.
pub fn archive(plan: &str, query: &str) -> Result<String, ParseError> {
    let add = |object: &mut Object| {
        if !object.contains_key(QUERY_TEXT) {
            object.insert(QUERY_TEXT.into(), query.into());
        }
    };
    let mut plan = read(plan)?;
    match &mut plan {
        Value::Array(items) => {
            if let Some(Value::Object(first)) = items.first_mut() {
                add(first);
            }
        }
        Value::Object(object) => add(object),
        _ => {}
    }
    serde_json::to_string_pretty(&plan).map_err(|error| ParseError::NotJson(error.to_string()))
}

/// A name for the file, after the table the plan spent the most time in: what a
/// plan is remembered by.
pub fn suggested_filename(document: &ExplainDocument) -> String {
    let heaviest = document.measured_slowest_first();
    let subject = heaviest
        .iter()
        .find_map(|node| node.subject())
        .unwrap_or_else(|| document.root().node_type.clone());
    let name = subject.replace(['.', '/', ' '], "-").to_lowercase();
    let name = if name.is_empty() { "explain" } else { &name };
    format!("{name}-plan.json")
}
