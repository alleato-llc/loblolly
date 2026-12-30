//! A `CREATE INDEX` worth trying, read out of a scan's conditions.
//!
//! A candidate and not a verdict: whether an index pays for itself depends on the
//! table's other queries and on how often it is written to, and a plan knows
//! neither. Conditions an ordinary index cannot serve, such as a function of a
//! column or an `OR`, are passed over, and nothing is suggested when none is left.

use crate::model::document::ExplainDocument;
use crate::model::json;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;
use crate::sql::token::is_keyword;

/// Columns of the row itself, which cannot be indexed.
const SYSTEM_COLUMNS: [&str; 6] = ["ctid", "tableoid", "xmin", "xmax", "cmin", "cmax"];

/// None as well when the index a scan already uses has every column there is to
/// suggest, and for a partition: its index belongs on the table, whose name the
/// plan does not give.
pub fn candidate(node: &PlanNode, document: &ExplainDocument) -> Option<String> {
    let relation = node.relation_name.as_deref()?;
    let is_under_append = node.parent.is_some_and(|id| {
        let kind = document.nodes[id].kind;
        matches!(kind, NodeKind::Append | NodeKind::MergeAppend)
    });
    if is_under_append && node.partition_alias_base().is_some() {
        return None;
    }
    let filtered = columns(node, "Filter");
    if filtered.is_empty() {
        return None;
    }
    let mut found = match node.kind {
        NodeKind::IndexScan | NodeKind::IndexOnlyScan => columns(node, "Index Cond"),
        NodeKind::BitmapHeapScan => columns(node, "Recheck Cond"),
        _ => Vec::new(),
    };
    let known: Vec<String> = found.iter().map(|(name, _)| name.clone()).collect();
    if filtered.iter().all(|(name, _)| known.contains(name)) {
        return None;
    }
    found.extend(filtered);

    // Columns compared for equality first: an index can use only one range, and
    // nothing that comes after it.
    let mut names: Vec<&str> = Vec::new();
    for (name, _) in found.iter().filter(|(_, is_equality)| *is_equality) {
        if !names.contains(&name.as_str()) {
            names.push(name);
        }
    }
    let range = found
        .iter()
        .find(|(name, is_equality)| !is_equality && !names.contains(&name.as_str()));
    names.extend(range.map(|(name, _)| name.as_str()));

    let table = match node.schema_name.as_deref() {
        Some(schema) if schema != "public" => format!("{}.{}", quoted(schema), quoted(relation)),
        _ => quoted(relation),
    };
    Some(format!("CREATE INDEX ON {table} ({});", names.join(", ")))
}

/// The columns a condition compares with something, and whether for equality.
fn columns(node: &PlanNode, key: &str) -> Vec<(String, bool)> {
    let text = json::get_text(&node.raw, key).unwrap_or_default();
    let alias = node.alias.as_deref().unwrap_or_default();
    clauses(&text)
        .into_iter()
        .filter_map(|clause| comparison(clause, alias))
        .collect()
}

/// A name as SQL has to spell it.
pub fn quoted(name: &str) -> String {
    let is_plain = !name.is_empty()
        && !name.starts_with(|c: char| c.is_ascii_digit())
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
        && !is_keyword(name);
    if is_plain {
        name.into()
    } else {
        format!("\"{}\"", name.replace('"', "\"\""))
    }
}

/// The parts of a condition that all have to hold. None if any one of several is
/// enough.
fn clauses(text: &str) -> Vec<&str> {
    let text = without_brackets(text);
    let mut parts = Vec::new();
    let mut start = 0;
    let mut index = 0;
    while index < text.len() {
        let rest = &text[index..];
        if rest.starts_with(" OR ") {
            return Vec::new();
        }
        if rest.starts_with(" AND ") {
            parts.push(&text[start..index]);
            index += 5;
            start = index;
        } else {
            index += step(text, index);
        }
    }
    if !text.is_empty() {
        parts.push(&text[start..]);
    }
    parts
}

/// `alias.column = something`, as its column and whether it is an equality.
fn comparison(clause: &str, alias: &str) -> Option<(String, bool)> {
    let clause = without_brackets(clause);
    let (operand, rest) = if clause.starts_with('(') {
        // `(column)::text`, which is how a varchar is compared. Other casts change
        // the value, and an index on the column does not help those.
        let end = step(clause, 0);
        let rest = clause[end..].strip_prefix("::text")?;
        (clause.get(1..end - 1)?, rest)
    } else {
        let mut end = name_end(clause)?;
        if clause[end..].starts_with('.') {
            end += 1 + name_end(&clause[end + 1..])?;
        }
        clause.split_at(end)
    };
    let first = name_end(operand)?;
    let (qualifier, column) = match operand[first..].strip_prefix('.') {
        Some(column) => (Some(&operand[..first]), column),
        None => (None, operand),
    };
    if name_end(column)? != column.len()
        || SYSTEM_COLUMNS.contains(&column)
        || qualifier.is_some_and(|it| unquoted(it) != alias)
    {
        return None;
    }

    let (operator, value) = rest.strip_prefix(' ')?.split_once(' ')?;
    let is_equality = match operator {
        "=" => true,
        "<" | ">" | "<=" | ">=" => false,
        _ => return None,
    };
    if value.starts_with("ALL ") || refers_to(value, qualifier) {
        return None;
    }
    Some((column.into(), is_equality))
}

/// Whether the other side of a comparison is made of the same row, which leaves
/// nothing to look up in an index.
fn refers_to(value: &str, qualifier: Option<&str>) -> bool {
    let mut index = 0;
    while index < value.len() {
        let rest = &value[index..];
        if rest.starts_with('\'') {
            index += step(value, index);
            continue;
        }
        let Some(length) = name_end(rest) else {
            index += rest.chars().next().map_or(1, char::len_utf8);
            continue;
        };
        let after = &rest[length..];
        match qualifier {
            Some(qualifier) if &rest[..length] == qualifier && after.starts_with('.') => {
                return true
            }
            Some(_) => {}
            // With no qualifiers to go by, a word on its own is a column. One in
            // capitals is a keyword, and before a bracket or a dot it is a
            // function or a relation.
            None => {
                let is_type = value[..index].ends_with("::");
                let is_column = !rest.starts_with(|c: char| c.is_ascii_uppercase())
                    && !after.starts_with(['(', '.', ' ']);
                if index_starts_operand(value, index) && is_column && !is_type {
                    return true;
                }
            }
        }
        index += length;
    }
    false
}

/// Whether a value begins here, and not the second word of a type's name.
fn index_starts_operand(value: &str, index: usize) -> bool {
    value[..index]
        .trim_end_matches('(')
        .chars()
        .next_back()
        .is_none_or(|c| c == ' ')
        && !value[..index].contains("::")
}

/// Without the brackets around all of it.
fn without_brackets(mut text: &str) -> &str {
    while text.starts_with('(') && step(text, 0) == text.len() && text.len() >= 2 {
        text = &text[1..text.len() - 1];
    }
    text
}

/// How far it is to what follows: past a whole string, quoted name or bracketed
/// part, or else past one character.
fn step(text: &str, index: usize) -> usize {
    let bytes = text.as_bytes();
    let closing = match bytes[index] {
        b'(' => {
            let mut at = index + 1;
            while at < bytes.len() && bytes[at] != b')' {
                at += step(text, at);
            }
            return (at + 1).min(bytes.len()) - index;
        }
        quote @ (b'\'' | b'"') => quote,
        first => {
            let is_ascii = first < 0x80;
            let length = text[index..].chars().next().map_or(1, char::len_utf8);
            return if is_ascii { 1 } else { length };
        }
    };
    let mut at = index + 1;
    while at < bytes.len() {
        if bytes[at] == closing {
            if bytes.get(at + 1) != Some(&closing) {
                return at + 1 - index;
            }
            at += 1;
        }
        at += 1;
    }
    bytes.len() - index
}

/// Where the name a text starts with ends.
fn name_end(text: &str) -> Option<usize> {
    let first = text.chars().next()?;
    if first == '"' {
        return Some(step(text, 0));
    }
    let starts = |c: char| c.is_ascii_alphabetic() || c == '_' || !c.is_ascii();
    if !starts(first) {
        return None;
    }
    let end = text.find(|c: char| !(starts(c) || c.is_ascii_digit() || c == '$'));
    Some(end.unwrap_or(text.len()))
}

fn unquoted(name: &str) -> String {
    match name.strip_prefix('"').and_then(|n| n.strip_suffix('"')) {
        Some(inner) => inner.replace("\"\"", "\""),
        None => name.into(),
    }
}
