import Foundation

/// Classification of a statement, used to decide how to run it safely.
public enum StatementKind: Sendable {
    case readOnly
    case mutating
    /// Something we could not classify — treated as mutating, on the safe side.
    case unknown

    public var isMutating: Bool { self != .readOnly }
}

public enum SQLInspector {
    /// Determines whether running this statement under `EXPLAIN ANALYZE` would
    /// change data.
    ///
    /// `EXPLAIN ANALYZE` genuinely executes its statement, so this drives
    /// whether the app wraps the run in a transaction it always rolls back.
    public static func classify(_ sql: String) -> StatementKind {
        let tokens = SQLTokenizer.tokenize(sql)
        // Skip leading comments to find the first real word.
        guard let first = tokens.first(where: { $0.kind != .comment }) else {
            return .unknown
        }

        switch first.text.lowercased() {
        case "select", "table", "values":
            // A CTE-less SELECT can still write via a data-modifying CTE, but
            // those must start with WITH, so this branch is safe.
            return .readOnly
        case "with":
            // WITH ... AS (INSERT ...) is a writing statement. Look for any
            // modifying keyword anywhere in the statement.
            let writes: Set<String> = ["insert", "update", "delete", "merge"]
            let hasWrite = tokens.contains {
                $0.kind == .keyword && writes.contains($0.text.lowercased())
            }
            return hasWrite ? .mutating : .readOnly
        case "insert", "update", "delete", "merge", "create", "drop", "alter",
             "truncate", "grant", "revoke", "refresh", "call", "do":
            return .mutating
        default:
            return .unknown
        }
    }

    /// Strips a leading `EXPLAIN ...` prefix so the app can apply its own
    /// options without doubling up.
    public static func strippingExplain(_ sql: String) -> String {
        let tokens = SQLTokenizer.tokenize(sql)
        guard let first = tokens.first(where: { $0.kind != .comment }),
              first.text.lowercased() == "explain" else { return sql }

        let nsString = sql as NSString
        var cursor = first.range.upperBound

        // An option list in parentheses may follow; skip the balanced group.
        if let next = tokens.first(where: {
            $0.range.location >= cursor && $0.kind != .comment
        }), next.text == "(" {
            var depth = 0
            for token in tokens where token.range.location >= next.range.location {
                if token.text == "(" { depth += 1 }
                if token.text == ")" {
                    depth -= 1
                    if depth == 0 {
                        cursor = token.range.upperBound
                        break
                    }
                }
            }
        } else {
            // Bare `EXPLAIN ANALYZE VERBOSE ...` form.
            let bareOptions: Set<String> = ["analyze", "analyse", "verbose"]
            for token in tokens where token.range.location >= cursor {
                guard token.kind != .comment else { continue }
                if bareOptions.contains(token.text.lowercased()) {
                    cursor = token.range.upperBound
                } else {
                    break
                }
            }
        }

        guard cursor < nsString.length else { return sql }
        return nsString
            .substring(from: cursor)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
