import Foundation

/// Classification of a statement, used to decide how to run it safely.
public enum StatementKind: Sendable {
    case readOnly
    case mutating
    /// Something we could not classify — treated as mutating, on the safe side.
    case unknown

    public var isMutating: Bool { self != .readOnly }
}

/// Whether a statement opens, closes, or leaves alone the transaction around
/// it.
public enum TransactionEffect: Sendable, Equatable {
    case none
    case begins
    case commits
    case rollsBack
    /// `COMMIT AND CHAIN`: ends one transaction and opens the next.
    case chains

    /// Whether this leaves no transaction open afterwards.
    public var ends: Bool { self == .commits || self == .rollsBack }
}

public enum SQLInspector {
    /// Determines whether running this statement under `EXPLAIN ANALYZE` would
    /// change data.
    ///
    /// `EXPLAIN ANALYZE` genuinely executes its statement, so this drives
    /// whether the app wraps the run in a transaction it always rolls back.
    ///
    /// Works from the words of the statement, so a `SELECT` that calls a
    /// function which writes still reads as read-only: nothing in the text says
    /// otherwise.
    public static func classify(_ sql: String) -> StatementKind {
        let tokens = words(of: sql)
        guard let first = tokens.first else { return .unknown }

        switch first.text.lowercased() {
        case "select", "table", "values":
            // `SELECT ... INTO t` creates a table. `into` is reserved, so an
            // unquoted one cannot be a column name.
            return containsKeyword(["into"], in: tokens) ? .mutating : .readOnly
        case "with":
            // WITH ... AS (INSERT ...) is a writing statement. Look for any
            // modifying keyword anywhere in the statement. `MERGE` needs no
            // entry: its actions are spelled with the other three.
            return containsKeyword(["insert", "update", "delete", "into"], in: tokens)
                ? .mutating : .readOnly
        case "explain":
            // Only ANALYZE runs the statement, and then what matters is what
            // the statement is.
            guard explainExecutes(tokens) else { return .readOnly }
            let inner = strippingExplain(sql)
            return inner == sql ? .unknown : classify(inner)
        case "show", "set", "reset", "fetch", "listen", "unlisten":
            // Session settings, not data: there is nothing to undo, and a `SET`
            // inside a transaction would vanish when it was rolled back.
            return .readOnly
        case "insert", "update", "delete", "merge", "create", "drop", "alter",
             "truncate", "grant", "revoke", "refresh", "call", "do":
            return .mutating
        default:
            return .unknown
        }
    }

    /// Classifies the statement the analyzer would run for `sql`.
    ///
    /// It strips any `EXPLAIN` that was typed and adds its own, with ANALYZE, so
    /// `EXPLAIN DELETE ...` in the editor is a statement that deletes -- where
    /// `classify` rightly says that typing it at a console is harmless.
    public static func classifyForAnalysis(_ sql: String) -> StatementKind {
        classify(strippingExplain(sql))
    }

    /// Statements Postgres refuses to run inside a transaction block, limited
    /// to those that destroy nothing.
    ///
    /// The console runs these on their own. `DROP DATABASE` is deliberately not
    /// here: it cannot be wrapped either, but the server's refusal is a better
    /// answer than running it unprotected.
    public static func requiresNoTransaction(_ sql: String) -> Bool {
        let tokens = words(of: sql).map { $0.text.lowercased() }
        switch tokens.first {
        case "vacuum":
            return true
        case "create", "reindex":
            // `CREATE [UNIQUE] INDEX CONCURRENTLY`, `REINDEX TABLE CONCURRENTLY`.
            return tokens.prefix(4).contains("concurrently")
                || (tokens.first == "reindex" && tokens.contains("concurrently"))
        default:
            return false
        }
    }

    /// Whether the statement can be read through a cursor, which is what lets a
    /// row cap stop the server instead of merely ignoring what it sends.
    public static func supportsCursor(_ sql: String) -> Bool {
        guard classify(sql) == .readOnly,
              let first = words(of: sql).first?.text.lowercased() else { return false }
        return ["select", "table", "values", "with"].contains(first)
    }

    /// What a statement does to the surrounding transaction.
    ///
    /// The console tracks whether a transaction is open so it can offer Commit
    /// and Roll Back, and it has to notice a `BEGIN` the person typed
    /// themselves as well as the one it issues on their behalf.
    public static func transactionEffect(_ sql: String) -> TransactionEffect {
        var rest = words(of: sql).map { $0.text.lowercased() }
        guard !rest.isEmpty else { return .none }
        let first = rest.removeFirst()

        // `COMMIT PREPARED 'x'` finishes somebody else's prepared transaction
        // and leaves this session exactly where it was.
        if rest.first == "prepared" { return .none }
        // Noise words: `ROLLBACK WORK TO x` is `ROLLBACK TO x`.
        if let word = rest.first, ["work", "transaction"].contains(word), first != "prepare" {
            rest.removeFirst()
        }
        let chains = Array(rest.prefix(2)) == ["and", "chain"]

        switch first {
        case "begin", "start":
            return .begins
        case "commit", "end":
            return chains ? .chains : .commits
        case "rollback", "abort":
            // `ROLLBACK TO SAVEPOINT` rewinds within the transaction rather
            // than ending it.
            if rest.first == "to" { return .none }
            return chains ? .chains : .rollsBack
        case "prepare":
            // `PREPARE TRANSACTION` hands the work to the server and leaves
            // this session with none open; plain `PREPARE` names a query.
            return rest.first == "transaction" ? .commits : .none
        default:
            return .none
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

    // MARK: - Helpers

    /// The statement's tokens without comments or opening parentheses, so
    /// `(SELECT 1)` starts with `SELECT`.
    private static func words(of sql: String) -> [SQLToken] {
        Array(SQLTokenizer.tokenize(sql)
            .filter { $0.kind != .comment }
            .drop { $0.text == "(" })
    }

    private static func containsKeyword(_ names: Set<String>, in tokens: [SQLToken]) -> Bool {
        tokens.contains { $0.kind == .keyword && names.contains($0.text.lowercased()) }
    }

    /// Whether an `EXPLAIN` has ANALYZE on, in either spelling.
    private static func explainExecutes(_ tokens: [SQLToken]) -> Bool {
        let words = tokens.dropFirst().map { $0.text.lowercased() }
        guard words.first == "(" else {
            return words.prefix(2).contains { $0 == "analyze" || $0 == "analyse" }
        }
        let options = Array(words.prefix { $0 != ")" })
        guard let index = options.firstIndex(where: { $0 == "analyze" || $0 == "analyse" })
        else { return false }
        let value = index + 1 < options.count ? options[index + 1] : ","
        return !["false", "off", "0"].contains(value)
    }
}
