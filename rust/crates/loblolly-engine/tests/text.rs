use loblolly_engine::format;
use loblolly_engine::sql::{strip_explain, tokenize, TokenKind};

#[test]
fn rounding_never_prints_a_full_unit_of_the_smaller_size() {
    for (value, expected) in [
        (0.0, "0"),
        (0.25, "0.25"),
        (999.4, "999"),
        (999.7, "1k"),
        (999_999.0, "1M"),
        (48_300.0, "48.3k"),
        (1.2e6, "1.2M"),
        (2.5e9, "2.5B"),
    ] {
        assert_eq!(format::rows(value), expected);
    }
    for (value, expected) in [
        (0.0, "0 ms"),
        (0.43, "430 µs"),
        (0.9996, "1 ms"),
        (12.44, "12.4 ms"),
        (999.7, "1 s"),
        (1_830.0, "1.83 s"),
        (59_990.0, "1m 0s"),
        (119_990.0, "2m 0s"),
    ] {
        assert_eq!(format::duration(value), expected);
    }
    assert_eq!(format::duration(None), "—");
    assert_eq!(format::blocks(1_536), "12 MB");
    assert_eq!(format::kilobytes(1_023.7), "1 MB");
    assert_eq!(
        (format::share(0.094).as_str(), format::share(0.42).as_str()),
        ("9.4%", "42%")
    );
    assert_eq!(
        (format::factor(1.44).as_str(), format::factor(59.6).as_str()),
        ("1.44x", "60x")
    );
}

#[test]
fn an_explain_that_was_typed_is_taken_off() {
    for (sql, expected) in [
        ("SELECT 1", "SELECT 1"),
        ("EXPLAIN SELECT 1", "SELECT 1"),
        ("explain analyze verbose SELECT 1", "SELECT 1"),
        ("EXPLAIN (ANALYZE, FORMAT JSON) SELECT (1)", "SELECT (1)"),
        ("-- why\nEXPLAIN /* so */ ANALYZE SELECT 1", "SELECT 1"),
        ("EXPLAIN (SELECT 1", "(SELECT 1"),
        ("EXPLAIN", "EXPLAIN"),
        ("", ""),
        // A name, not the keyword.
        ("\"explain\" x", "\"explain\" x"),
    ] {
        assert_eq!(strip_explain(sql), expected, "{sql}");
    }
}

#[test]
fn names_inside_strings_and_comments_are_not_names() {
    use TokenKind::*;
    let kinds = |sql: &str| {
        tokenize(sql)
            .into_iter()
            .map(|t| t.kind)
            .collect::<Vec<_>>()
    };
    assert_eq!(kinds("a--b\nc"), [Name, Comment, Name]);
    assert_eq!(kinds("/* a /* b */ c */ d"), [Comment, Name]);
    assert_eq!(kinds("'it''s' x"), [String, Name]);
    assert_eq!(kinds(r"E'it\'s' x"), [String, Name]);
    assert_eq!(kinds(r"'a\' x"), [String, Name]);
    assert_eq!(kinds("$b$ a $$ b $b$ x"), [String, Name]);
    assert_eq!(kinds("$1 1.5e-3 .5"), [Symbol, Number, Number, Number]);
    assert_eq!(kinds("héé.b"), [Name, Symbol, Name]);
    // Unterminated ones run to the end instead of failing.
    for sql in ["'a", "\"a", "/* a", "$$ a", "E'\\", "'", "\"", "$"] {
        assert_eq!(kinds(sql).len(), 1, "{sql}");
    }
}

#[test]
fn a_quoted_name_reads_as_postgres_knows_it() {
    let tokens = tokenize(r#"x "Odd ""Name""" y"#);
    assert_eq!(tokens[1].text, r#"Odd "Name""#);
    assert_eq!(tokens[1].range, 2..16);
}
