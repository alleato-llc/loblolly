use std::ops::Range;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum TokenKind {
    Keyword,
    Name,
    /// A double-quoted name.
    QuotedName,
    String,
    Number,
    Comment,
    Symbol,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Token {
    pub kind: TokenKind,
    /// Where it is in the text, in bytes.
    pub range: Range<usize>,
    /// As written, except that a quoted name has lost its quotes and so can be
    /// compared with what a plan calls it.
    pub text: String,
}

impl Token {
    pub fn is_name(&self) -> bool {
        matches!(self.kind, TokenKind::Name | TokenKind::QuotedName)
    }
}

/// Words that are not to be taken for the name of a table or a column.
const KEYWORDS: &[&str] = &[
    "select",
    "from",
    "where",
    "group",
    "by",
    "having",
    "order",
    "limit",
    "offset",
    "join",
    "inner",
    "left",
    "right",
    "full",
    "outer",
    "cross",
    "lateral",
    "on",
    "using",
    "as",
    "with",
    "recursive",
    "union",
    "all",
    "intersect",
    "except",
    "insert",
    "into",
    "values",
    "update",
    "set",
    "delete",
    "returning",
    "distinct",
    "case",
    "when",
    "then",
    "else",
    "end",
    "and",
    "or",
    "not",
    "in",
    "exists",
    "between",
    "like",
    "ilike",
    "similar",
    "is",
    "null",
    "true",
    "false",
    "asc",
    "desc",
    "nulls",
    "first",
    "last",
    "over",
    "partition",
    "window",
    "filter",
    "within",
    "fetch",
    "next",
    "rows",
    "only",
    "explain",
    "analyze",
    "verbose",
    "costs",
    "buffers",
    "format",
    "json",
    "settings",
    "timing",
    "summary",
    "begin",
    "commit",
    "rollback",
    "create",
    "table",
    "index",
    "view",
    "materialized",
    "primary",
    "key",
    "foreign",
    "references",
    "unique",
    "check",
    "default",
    "cast",
    "interval",
    "array",
    "any",
    "some",
    "current_date",
    "current_timestamp",
    "now",
    "coalesce",
    "nullif",
    "grouping",
    "sets",
    "cube",
    "rollup",
    "tablesample",
    "conflict",
    "do",
    "nothing",
    "cascade",
    "restrict",
    "if",
    "concurrently",
];

pub(crate) fn is_keyword(word: &str) -> bool {
    KEYWORDS
        .iter()
        .any(|keyword| keyword.eq_ignore_ascii_case(word))
}

/// Splits SQL into tokens. Forgiving: something unterminated runs to the end.
///
/// A lexer and not a search, because names turn up inside strings, comments and
/// dollar quotes too.
pub fn tokenize(sql: &str) -> Vec<Token> {
    let mut tokens: Vec<Token> = Vec::new();
    let mut start = 0;
    while let Some(first) = sql[start..].chars().next() {
        if first.is_whitespace() {
            start += first.len_utf8();
            continue;
        }
        let rest = &sql[start..];
        let (mut kind, length) = scan(rest, first);
        let written = &rest[..length];
        // Postgres takes most of these words as names too, and beside a dot a word
        // cannot be anything else: `o.key`, `first.id`.
        let is_qualified =
            tokens.last().is_some_and(|token| token.text == ".") || rest[length..].starts_with('.');
        if kind == TokenKind::Name && !is_qualified && is_keyword(written) {
            kind = TokenKind::Keyword;
        }
        tokens.push(Token {
            kind,
            range: start..start + length,
            text: match kind {
                TokenKind::QuotedName => {
                    let inner = &written[1..];
                    inner
                        .strip_suffix('"')
                        .unwrap_or(inner)
                        .replace("\"\"", "\"")
                }
                _ => written.to_string(),
            },
        });
        start += length;
    }
    tokens
}

/// The kind and length of the token `rest` starts with.
fn scan(rest: &str, first: char) -> (TokenKind, usize) {
    let second = rest[first.len_utf8()..].chars().next();
    match (first, second) {
        ('-', Some('-')) => (TokenKind::Comment, rest.find('\n').unwrap_or(rest.len())),
        ('/', Some('*')) => (TokenKind::Comment, block_comment(rest)),
        ('\'', _) => (TokenKind::String, quoted(rest, 1, '\'', false)),
        // E'...' makes backslash an escape, so `E'it\'s'` is one string.
        ('e' | 'E', Some('\'')) => (TokenKind::String, quoted(rest, 2, '\'', true)),
        ('"', _) => (TokenKind::QuotedName, quoted(rest, 1, '"', false)),
        ('$', _) => match dollar_tag(rest) {
            Some(tag) => {
                let body = &rest[tag.len()..];
                let length = body.find(tag).map_or(rest.len(), |end| end + 2 * tag.len());
                (TokenKind::String, length)
            }
            None => (TokenKind::Symbol, 1),
        },
        ('0'..='9', _) | ('.', Some('0'..='9')) => (TokenKind::Number, number(rest)),
        _ if starts_word(first) => {
            let end = rest.find(|c| !continues_word(c)).unwrap_or(rest.len());
            (TokenKind::Name, end)
        }
        _ => (TokenKind::Symbol, first.len_utf8()),
    }
}

/// Postgres nests these.
fn block_comment(rest: &str) -> usize {
    let bytes = rest.as_bytes();
    let (mut index, mut depth) = (0, 0);
    while index < bytes.len() {
        match bytes.get(index..index + 2) {
            Some(b"/*") => {
                depth += 1;
                index += 2;
            }
            Some(b"*/") => {
                depth -= 1;
                index += 2;
                if depth == 0 {
                    return index;
                }
            }
            _ => index += 1,
        }
    }
    rest.len()
}

/// Up to and including the closing quote. A doubled one is part of the text.
fn quoted(rest: &str, opening: usize, quote: char, backslash_escapes: bool) -> usize {
    let mut characters = rest.char_indices().skip(opening).peekable();
    while let Some((index, character)) = characters.next() {
        if backslash_escapes && character == '\\' {
            characters.next();
        } else if character == quote && characters.next_if(|&(_, next)| next == quote).is_none() {
            return index + 1;
        }
    }
    rest.len()
}

/// `$$` or `$body$`. Not `$1`, which has no closing dollar.
fn dollar_tag(rest: &str) -> Option<&str> {
    let end = 1 + rest[1..].find(|c| c == '$' || !continues_word(c))?;
    rest[end..].starts_with('$').then(|| &rest[..=end])
}

fn number(rest: &str) -> usize {
    let mut previous = ' ';
    for (index, character) in rest.char_indices() {
        let signs_exponent = matches!(character, '+' | '-') && matches!(previous, 'e' | 'E');
        if !(matches!(character, '0'..='9' | '.' | 'e' | 'E') || signs_exponent) {
            return index;
        }
        previous = character;
    }
    rest.len()
}

fn starts_word(character: char) -> bool {
    character.is_ascii_alphabetic() || character == '_' || !character.is_ascii()
}

fn continues_word(character: char) -> bool {
    starts_word(character) || character.is_ascii_digit() || character == '$'
}
