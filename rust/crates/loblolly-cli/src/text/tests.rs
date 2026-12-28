use super::*;

#[test]
fn control_characters_never_reach_the_terminal() {
    assert_eq!(clean("a\u{1b}[31mb\u{9b}c\r\nd\te"), "a [31mb c d e");
}

#[test]
fn wrapping() {
    assert_eq!(wrap("one two  three", 7), ["one two", "three"]);
    assert_eq!(wrap("a abcdefgh b", 3), ["a", "abc", "def", "gh", "b"]);
    assert_eq!(wrap("", 10), [""]);
    assert_eq!(wrap("héé wörld", 5), ["héé", "wörld"]);
    // Two columns each.
    assert_eq!(wrap("注文 状態", 5), ["注文", "状態"]);
    assert_eq!(wrap("注文", 1), ["注", "文"]);
    assert_eq!(wrap("ab", 0), ["a", "b"]);
}

#[test]
fn trees() {
    assert_eq!(
        tree_prefixes(&[0, 1, 2, 2, 1, 2]),
        ["", "├─ ", "│  ├─ ", "│  └─ ", "└─ ", "   └─ "]
    );
}
