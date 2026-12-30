//! Several statements in one text, and the values for their parameters.
//!
//! Reads plain SQL files, and query files written for sqlc: a query's name from its
//! `-- name: GetOrder :one`, and named parameters turned into the numbered ones
//! that Postgres takes.

use super::token::{tokenize, Token, TokenKind};
use crate::model::json;
use serde_json::Value;
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Statement {
    /// From an sqlc annotation.
    pub name: Option<String>,
    pub sql: String,
    /// The names of the parameters that had one, with their numbers.
    pub parameters: Vec<(usize, String)>,
}

/// The statements in a text, without the semicolons between them.
///
/// A text that is one plain statement comes back as it was, comments and all, so
/// that a position in it stays where it is.
pub fn statements(text: &str) -> Vec<Statement> {
    let tokens = tokenize(text);
    let mut found = Vec::new();
    let mut name = None;
    // Where the statement being read starts, and where its last token ends.
    let mut open: Option<(usize, usize)> = None;
    for token in &tokens {
        if token.kind == TokenKind::Comment {
            if open.is_none() {
                name = annotated_name(&token.text).or(name);
            }
        } else if token.kind == TokenKind::Symbol && token.text == ";" {
            if let Some((start, end)) = open.take() {
                found.push((name.take(), &text[start..end]));
            }
        } else {
            let start = open.map_or(token.range.start, |(start, _)| start);
            open = Some((start, token.range.end));
        }
    }
    if let Some((start, end)) = open {
        found.push((name.take(), &text[start..end]));
    }
    if let [(None, _)] = found[..] {
        return vec![Statement {
            name: None,
            sql: text.into(),
            parameters: Vec::new(),
        }];
    }
    found
        .into_iter()
        .map(|(name, sql)| {
            // `@name` is only a parameter to sqlc. Elsewhere @ is an operator.
            let (sql, parameters) = if name.is_some() {
                numbered(sql)
            } else {
                (sql.into(), Vec::new())
            };
            Statement {
                name,
                sql,
                parameters,
            }
        })
        .collect()
}

/// `GetOrder` from `-- name: GetOrder :one`.
fn annotated_name(comment: &str) -> Option<String> {
    let text = comment
        .strip_prefix("--")
        .or_else(|| comment.strip_prefix("/*"))?;
    let mut words = text.trim_start().strip_prefix("name:")?.split_whitespace();
    let name = words.next()?;
    words
        .next()
        .is_some_and(|command| command.starts_with(':'))
        .then(|| name.into())
}

/// The highest number among parameters like `$2`.
pub fn parameter_count(sql: &str) -> usize {
    let tokens = tokenize(sql);
    let numbers = tokens.windows(2).filter_map(|pair| {
        let is_parameter = pair[0].text == "$"
            && pair[0].kind == TokenKind::Symbol
            && pair[1].kind == TokenKind::Number
            && pair[0].range.end == pair[1].range.start;
        is_parameter.then(|| pair[1].text.parse().ok()).flatten()
    });
    // Postgres takes no more than this, and a number to loop to should have an end.
    numbers
        .filter(|&number| number <= 65_535)
        .max()
        .unwrap_or(0)
}

/// Puts numbers in place of sqlc's `@name`, `sqlc.arg(name)`, `sqlc.narg(name)` and
/// `sqlc.slice(name)`, and spells out `sqlc.embed(table)`.
fn numbered(sql: &str) -> (String, Vec<(usize, String)>) {
    let tokens = tokenize(sql);
    let first = parameter_count(sql) + 1;
    let mut names: Vec<(usize, String)> = Vec::new();
    let mut number_of = |name: &str| {
        let known = names.iter().find(|(_, other)| other == name);
        let number = known.map_or(first + names.len(), |(number, _)| *number);
        if known.is_none() {
            names.push((number, name.into()));
        }
        format!("${number}")
    };

    let mut output = String::new();
    let mut copied = 0;
    let mut index = 0;
    while index < tokens.len() {
        let (length, replacement) = if let Some((function, argument)) = call(&tokens[index..]) {
            let replacement = match function {
                "embed" => format!("{argument}.*"),
                _ => number_of(argument),
            };
            (6, replacement)
        } else if let Some(name) = at_name(&tokens, index) {
            (2, number_of(name))
        } else {
            index += 1;
            continue;
        };
        output += &sql[copied..tokens[index].range.start];
        output += &replacement;
        index += length;
        copied = tokens[index - 1].range.end;
    }
    output += &sql[copied..];
    (output, names)
}

/// `sqlc.arg(name)`, as `arg` and `name`.
fn call(tokens: &[Token]) -> Option<(&str, &str)> {
    let [scope, dot, function, open, argument, close, ..] = tokens else {
        return None;
    };
    let is_call = scope.text == "sqlc" && dot.text == "." && open.text == "(" && close.text == ")";
    let is_known = ["arg", "narg", "slice", "embed"].contains(&function.text.as_str());
    let name = argument.text.trim_matches('\'');
    (is_call && is_known && !name.is_empty()).then_some((function.text.as_str(), name))
}

/// The name in `@name`, unless the @ is the end of an operator such as `<@`.
fn at_name(tokens: &[Token], index: usize) -> Option<&str> {
    let (at, name) = (&tokens[index], tokens.get(index + 1)?);
    let is_word = matches!(name.kind, TokenKind::Name | TokenKind::Keyword);
    let before = index.checked_sub(1).map(|before| &tokens[before]);
    let ends_operator = before.is_some_and(|before| {
        before.range.end == at.range.start && "<>@~!|&?#-+*/%^".contains(before.text.as_str())
    });
    let is_parameter =
        at.text == "@" && is_word && at.range.end == name.range.start && !ends_operator;
    is_parameter.then_some(name.text.as_str())
}

/// Values for parameters, by number or name. None is NULL.
type Values = BTreeMap<String, Option<String>>;

/// Values for the parameters of one query or of many.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Parameters {
    everywhere: Values,
    by_query: BTreeMap<String, Values>,
}

impl Parameters {
    /// Reads a file of values. A query's name leads to its own; any other name is a
    /// parameter, for whichever query has it:
    ///
    /// `{ "tenant": 7, "GetOrder": { "1": 42, "status": "open" } }`
    pub fn from_json(text: &str) -> Result<Self, String> {
        let file: Value = serde_json::from_str(text.trim_start_matches('\u{feff}'))
            .map_err(|_| "It is not valid JSON.".to_string())?;
        let Value::Object(file) = file else {
            return Err("It has to be a JSON object.".into());
        };
        let mut parameters = Self::default();
        for (key, value) in &file {
            if let Value::Object(own) = value {
                let mut values = Values::new();
                for (name, value) in own {
                    values.insert(name.clone(), literal(&format!("{key}.{name}"), value)?);
                }
                parameters.by_query.insert(key.clone(), values);
            } else {
                parameters.set(key, literal(key, value)?);
            }
        }
        Ok(parameters)
    }

    /// Gives a value to every query that has a parameter by this number or name.
    pub fn set(&mut self, name: &str, value: Option<String>) {
        self.everywhere.insert(name.into(), value);
    }

    /// The values a statement needs, in order. The error is which are missing.
    pub fn values(
        &self,
        query: &str,
        statement: &Statement,
    ) -> Result<Vec<Option<String>>, String> {
        let own = self.by_query.get(query);
        let mut values = Vec::new();
        let mut missing = Vec::new();
        for number in 1..=parameter_count(&statement.sql) {
            let named = statement.parameters.iter().find(|it| it.0 == number);
            let name = named.map(|it| it.1.as_str());
            let key = number.to_string();
            let value = [own, Some(&self.everywhere)]
                .into_iter()
                .flatten()
                .find_map(|given| name.and_then(|name| given.get(name)).or(given.get(&key)));
            match value {
                Some(value) => values.push(value.clone()),
                None => missing.push(name.map_or(format!("${number}"), String::from)),
            }
        }
        if missing.is_empty() {
            Ok(values)
        } else {
            Err(format!(
                "There is no value for {}. Give one with --param {}=VALUE, or in a --params file.",
                missing.join(", "),
                missing[0].trim_start_matches('$')
            ))
        }
    }
}

/// A value as Postgres reads it from a string.
fn literal(name: &str, value: &Value) -> Result<Option<String>, String> {
    match value {
        Value::Null => Ok(None),
        Value::Array(_) => array(value)
            .map(Some)
            .ok_or_else(|| format!("{name} has something in its list that is not a plain value.")),
        Value::Object(_) => Err(format!(
            "{name} is an object. Write JSON for a query as a string."
        )),
        _ => Ok(json::text(value)),
    }
}

/// `{"a","b"}`, which is how an array is written. Quoted throughout, so that a comma
/// or a brace inside one is only itself.
fn array(value: &Value) -> Option<String> {
    match value {
        Value::Null => Some("NULL".into()),
        Value::Array(items) => {
            let items: Option<Vec<String>> = items.iter().map(array).collect();
            Some(format!("{{{}}}", items?.join(",")))
        }
        Value::Object(_) => None,
        _ => {
            let text = json::text(value)?
                .replace('\\', "\\\\")
                .replace('"', "\\\"");
            Some(format!("\"{text}\""))
        }
    }
}
