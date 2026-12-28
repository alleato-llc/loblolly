//! Forgiving reads of EXPLAIN's JSON. The key set grows with every Postgres
//! release, and a few numbers arrive as strings, so nothing here is an error:
//! a field that is missing or strange is simply absent.

use serde_json::{Map, Value};

pub type Object = Map<String, Value>;

pub fn number(value: &Value) -> Option<f64> {
    match value {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.parse().ok(),
        Value::Bool(b) => Some(f64::from(u8::from(*b))),
        _ => None,
    }
}

pub fn integer(value: &Value) -> Option<i64> {
    if let Some(exact) = value.as_i64() {
        return Some(exact);
    }
    // `as` would quietly clamp a number that does not fit.
    let rounded = number(value)?.round();
    (rounded >= i64::MIN as f64 && rounded < i64::MAX as f64).then_some(rounded as i64)
}

pub fn text(value: &Value) -> Option<String> {
    match value {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(match n.as_f64() {
            // 1.0 reads as "1", as it does everywhere else in Postgres.
            Some(d) if n.is_f64() && d.fract() == 0.0 && d.abs() < 9e18 => (d as i64).to_string(),
            _ => n.to_string(),
        }),
        Value::Bool(b) => Some(b.to_string()),
        _ => None,
    }
}

/// Any value on one line. Objects come out sorted by key, which is how
/// `serde_json` holds them.
pub fn display(value: &Value) -> String {
    match value {
        Value::Null => "null".into(),
        Value::Array(items) => items.iter().map(display).collect::<Vec<_>>().join(", "),
        Value::Object(fields) => fields
            .iter()
            .map(|(key, value)| format!("{key}: {}", display(value)))
            .collect::<Vec<_>>()
            .join(", "),
        other => text(other).unwrap_or_default(),
    }
}

pub fn get_number(object: &Object, key: &str) -> Option<f64> {
    object.get(key).and_then(number)
}

pub fn get_integer(object: &Object, key: &str) -> Option<i64> {
    object.get(key).and_then(integer)
}

pub fn get_text(object: &Object, key: &str) -> Option<String> {
    object.get(key).and_then(text)
}
