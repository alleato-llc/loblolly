//! Enough SQL to find things in a statement. No grammar.

pub mod links;
pub mod statements;
pub mod token;

pub use links::{LinkRole, LinkedRange, QueryLinks};
pub use statements::{statements, Parameters, Statement};
pub use token::{tokenize, Token, TokenKind};

/// Whether running a statement might change data, going by its words. One that is
/// not recognized might. A `SELECT` of a function that writes is not caught:
/// nothing in the text says that it does.
pub fn may_change_data(sql: &str) -> bool {
    let tokens = tokenize(strip_explain(sql));
    let mut words = tokens
        .iter()
        .filter(|token| token.kind != TokenKind::Comment)
        .skip_while(|token| token.text == "(");
    let Some(first) = words.next() else {
        return false;
    };
    let mut has = |keywords: &[&str]| {
        words.any(|token| {
            token.kind == TokenKind::Keyword
                && keywords
                    .iter()
                    .any(|word| token.text.eq_ignore_ascii_case(word))
        })
    };
    match first.text.to_lowercase().as_str() {
        // `SELECT ... INTO t` creates a table.
        "select" | "table" | "values" => has(&["into"]),
        "with" => has(&["insert", "update", "delete", "into"]),
        "explain" | "show" | "set" | "reset" | "fetch" | "listen" | "unlisten" => false,
        _ => true,
    }
}

/// The statement inside an `EXPLAIN`, or the text as it was. What runs a query
/// adds its own `EXPLAIN`, and two do not nest.
pub fn strip_explain(sql: &str) -> &str {
    let tokens: Vec<Token> = tokenize(sql)
        .into_iter()
        .filter(|token| token.kind != TokenKind::Comment)
        .collect();
    let is = |token: &Token, word: &str| {
        token.kind != TokenKind::QuotedName && token.text.eq_ignore_ascii_case(word)
    };
    let Some((first, rest)) = tokens
        .split_first()
        .filter(|(first, _)| is(first, "explain"))
    else {
        return sql;
    };

    let mut end = first.range.end;
    if rest.first().is_some_and(|token| token.text == "(") {
        // An option list. Skip to the bracket that closes it.
        let mut depth = 0;
        for token in rest {
            match token.text.as_str() {
                "(" => depth += 1,
                ")" => depth -= 1,
                _ => {}
            }
            if depth == 0 {
                end = token.range.end;
                break;
            }
        }
    } else {
        // The older `EXPLAIN ANALYZE VERBOSE ...`.
        let is_option = |token: &&Token| {
            ["analyze", "analyse", "verbose"]
                .iter()
                .any(|word| is(token, word))
        };
        if let Some(last) = rest.iter().take_while(is_option).last() {
            end = last.range.end;
        }
    }
    match sql[end..].trim() {
        "" => sql,
        statement => statement,
    }
}
