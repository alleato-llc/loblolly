import Foundation

/// A lexical token in a SQL string, with its range in UTF-16 offsets so it can
/// be handed straight to `NSTextView` for styling.
public struct SQLToken: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case keyword
        case identifier
        /// A double-quoted identifier. `text` has the quotes stripped.
        case quotedIdentifier
        case string
        case number
        case comment
        case op
        case punctuation
        case whitespace
    }

    public let kind: Kind
    public let range: NSRange
    /// The token's text. For quoted identifiers this is the unquoted form, so
    /// it can be compared against Postgres catalog names directly.
    public let text: String

    public var isNameLike: Bool { kind == .identifier || kind == .quotedIdentifier }
}

/// A small, forgiving SQL lexer.
///
/// It exists to support two things: syntax colouring, and finding where a table
/// or alias is mentioned so plan nodes can be linked back to the query text. It
/// deliberately does not parse — no grammar, no AST — because linking only
/// needs to know *where the names are*, and a lexer handles the messy cases
/// (dollar quotes, nested comments, quoted identifiers) that naive string
/// search gets wrong.
public enum SQLTokenizer {

    /// Reserved and common non-reserved words worth colouring.
    public static let keywords: Set<String> = [
        "select", "from", "where", "group", "by", "having", "order", "limit",
        "offset", "join", "inner", "left", "right", "full", "outer", "cross",
        "lateral", "on", "using", "as", "with", "recursive", "union", "all",
        "intersect", "except", "insert", "into", "values", "update", "set",
        "delete", "returning", "distinct", "case", "when", "then", "else",
        "end", "and", "or", "not", "in", "exists", "between", "like", "ilike",
        "similar", "is", "null", "true", "false", "asc", "desc", "nulls",
        "first", "last", "over", "partition", "window", "filter", "within",
        "fetch", "next", "rows", "only", "explain", "analyze", "verbose",
        "costs", "buffers", "format", "json", "settings", "timing", "summary",
        "begin", "commit", "rollback", "create", "table", "index", "view",
        "materialized", "primary", "key", "foreign", "references", "unique",
        "check", "default", "cast", "interval", "array", "any", "some",
        "current_date", "current_timestamp", "now", "coalesce", "nullif",
        "grouping", "sets", "cube", "rollup", "tablesample", "conflict",
        "do", "nothing", "cascade", "restrict", "if", "concurrently",
    ]

    public static func tokenize(_ sql: String) -> [SQLToken] {
        let scalars = Array(sql.unicodeScalars)
        // Map scalar index -> UTF-16 offset so emitted ranges are valid NSRanges
        // even when the query contains non-BMP characters.
        var utf16Offsets = [Int](repeating: 0, count: scalars.count + 1)
        var offset = 0
        for (index, scalar) in scalars.enumerated() {
            utf16Offsets[index] = offset
            offset += UTF16.width(scalar)
        }
        utf16Offsets[scalars.count] = offset

        var tokens: [SQLToken] = []
        var i = 0

        func range(_ from: Int, _ to: Int) -> NSRange {
            NSRange(location: utf16Offsets[from], length: utf16Offsets[to] - utf16Offsets[from])
        }
        func text(_ from: Int, _ to: Int) -> String {
            String(String.UnicodeScalarView(scalars[from..<to]))
        }

        while i < scalars.count {
            let scalar = scalars[i]
            let start = i

            // --- whitespace ---
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                while i < scalars.count,
                      CharacterSet.whitespacesAndNewlines.contains(scalars[i]) { i += 1 }
                continue  // not emitted; nothing styles whitespace
            }

            // --- line comment ---
            if scalar == "-", i + 1 < scalars.count, scalars[i + 1] == "-" {
                while i < scalars.count, scalars[i] != "\n" { i += 1 }
                tokens.append(SQLToken(
                    kind: .comment, range: range(start, i), text: text(start, i)))
                continue
            }

            // --- block comment (Postgres nests them) ---
            if scalar == "/", i + 1 < scalars.count, scalars[i + 1] == "*" {
                var depth = 0
                while i < scalars.count {
                    if scalars[i] == "/", i + 1 < scalars.count, scalars[i + 1] == "*" {
                        depth += 1
                        i += 2
                    } else if scalars[i] == "*", i + 1 < scalars.count, scalars[i + 1] == "/" {
                        depth -= 1
                        i += 2
                        if depth == 0 { break }
                    } else {
                        i += 1
                    }
                }
                tokens.append(SQLToken(
                    kind: .comment, range: range(start, i), text: text(start, i)))
                continue
            }

            // --- single-quoted string, '' escapes the quote ---
            // An E prefix also makes backslash an escape, so `E'it\'s'` is one
            // string rather than a string followed by loose text.
            let isEscapeString = (scalar == "E" || scalar == "e")
                && i + 1 < scalars.count && scalars[i + 1] == "'"
            if scalar == "'" || isEscapeString {
                i += isEscapeString ? 2 : 1
                while i < scalars.count {
                    if isEscapeString, scalars[i] == "\\" {
                        i = min(i + 2, scalars.count)
                        continue
                    }
                    if scalars[i] == "'" {
                        if i + 1 < scalars.count, scalars[i + 1] == "'" { i += 2; continue }
                        i += 1
                        break
                    }
                    i += 1
                }
                tokens.append(SQLToken(
                    kind: .string, range: range(start, i), text: text(start, i)))
                continue
            }

            // --- dollar-quoted string: $tag$ ... $tag$ ---
            if scalar == "$", let tagEnd = dollarTagEnd(scalars, from: i) {
                let tag = text(i, tagEnd)
                i = tagEnd
                while i < scalars.count {
                    if scalars[i] == "$",
                       let candidateEnd = dollarTagEnd(scalars, from: i),
                       text(i, candidateEnd) == tag {
                        i = candidateEnd
                        break
                    }
                    i += 1
                }
                tokens.append(SQLToken(
                    kind: .string, range: range(start, i), text: text(start, i)))
                continue
            }

            // --- double-quoted identifier, "" escapes the quote ---
            if scalar == "\"" {
                i += 1
                var name = ""
                while i < scalars.count {
                    if scalars[i] == "\"" {
                        if i + 1 < scalars.count, scalars[i + 1] == "\"" {
                            name.unicodeScalars.append("\"")
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    name.unicodeScalars.append(scalars[i])
                    i += 1
                }
                tokens.append(SQLToken(
                    kind: .quotedIdentifier, range: range(start, i), text: name))
                continue
            }

            // --- number ---
            if isDigit(scalar)
                || (scalar == "." && i + 1 < scalars.count && isDigit(scalars[i + 1])) {
                while i < scalars.count,
                      isDigit(scalars[i]) || scalars[i] == "." || scalars[i] == "e"
                        || scalars[i] == "E"
                        || ((scalars[i] == "+" || scalars[i] == "-") && i > start
                            && (scalars[i - 1] == "e" || scalars[i - 1] == "E")) {
                    i += 1
                }
                tokens.append(SQLToken(
                    kind: .number, range: range(start, i), text: text(start, i)))
                continue
            }

            // --- identifier / keyword ---
            if isIdentifierStart(scalar) {
                while i < scalars.count, isIdentifierPart(scalars[i]) { i += 1 }
                let word = text(start, i)
                // Postgres accepts most of these words as names, and beside a
                // dot a word cannot be anything else: `o.key`, `first.id`.
                let isQualified = tokens.last?.text == "."
                    || (i < scalars.count && scalars[i] == ".")
                let kind: SQLToken.Kind =
                    !isQualified && keywords.contains(word.lowercased()) ? .keyword : .identifier
                tokens.append(SQLToken(kind: kind, range: range(start, i), text: word))
                continue
            }

            // --- punctuation vs operator ---
            if "(),;[]".unicodeScalars.contains(scalar) {
                i += 1
                tokens.append(SQLToken(
                    kind: .punctuation, range: range(start, i), text: text(start, i)))
                continue
            }

            i += 1
            tokens.append(SQLToken(kind: .op, range: range(start, i), text: text(start, i)))
        }

        return tokens
    }

    // MARK: - Character classes

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar >= "0" && scalar <= "9"
    }

    private static func isIdentifierStart(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
            || scalar == "_" || scalar.value > 127
    }

    private static func isIdentifierPart(_ scalar: Unicode.Scalar) -> Bool {
        isIdentifierStart(scalar) || isDigit(scalar) || scalar == "$"
    }

    /// If a `$` at `index` opens a dollar-quote tag, returns the index just
    /// past the closing `$`. `$$` and `$body$` both qualify; `$1` does not.
    private static func dollarTagEnd(_ scalars: [Unicode.Scalar], from index: Int) -> Int? {
        var j = index + 1
        while j < scalars.count, isIdentifierPart(scalars[j]), scalars[j] != "$" { j += 1 }
        guard j < scalars.count, scalars[j] == "$" else { return nil }
        return j + 1
    }
}
