import Foundation

/// Something typed at the console prompt.
public enum ConsoleCommand: Sendable, Equatable {
    case empty
    /// Run this against the server as-is.
    case sql(String)
    /// A backslash command that turned into a catalogue query. `label` is what
    /// the scrollback shows instead of the generated SQL, which is long and
    /// not what the person typed.
    case catalogue(sql: String, label: String)
    case toggle(ConsoleToggle)
    case help
    case clear
    case unknown(String)
}

/// A console setting that flips.
public enum ConsoleToggle: String, Sendable, Equatable {
    /// One row per screenful, field per line -- psql's `\x`.
    case expanded
    /// Report how long each statement took.
    case timing
}

/// Parses the console's input the way `psql` does: backslash commands are
/// interpreted here, everything else goes to the server untouched.
///
/// Only the handful of commands worth having are implemented, and each expands
/// to an ordinary catalogue query rather than to a special code path -- which
/// means `\dt` is inspectable, its result is a result set like any other, and
/// adding one is a matter of writing SQL.
public enum ConsoleParser {

    public static func parse(_ input: String) -> ConsoleCommand {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed.hasPrefix("\\") else { return .sql(trimmed) }

        var parts = trimmed.dropFirst().split(
            separator: " ", omittingEmptySubsequences: true)
        let name = parts.isEmpty ? "" : String(parts.removeFirst())
        // psql ignores a trailing semicolon on a backslash command.
        let argument = String(parts.joined(separator: " ")
            .reversed().drop { $0 == ";" || $0 == " " }.reversed())

        switch name {
        case "?", "h", "help":
            return .help
        case "clear", "cls":
            return .clear
        case "x":
            return .toggle(.expanded)
        case "timing":
            return .toggle(.timing)
        case "l", "list":
            return .catalogue(sql: databases, label: "\\l")
        case "dn":
            return .catalogue(sql: schemas, label: "\\dn")
        case "dt":
            return .catalogue(sql: tables(matching: argument), label: trimmed)
        case "di":
            return .catalogue(sql: indexes(matching: argument), label: trimmed)
        case "d":
            guard !argument.isEmpty else {
                return .catalogue(sql: tables(matching: ""), label: "\\d")
            }
            return .catalogue(sql: describe(argument), label: trimmed)
        case "conninfo":
            return .catalogue(sql: connectionInfo, label: "\\conninfo")
        default:
            return .unknown(name)
        }
    }

    /// One line per command, for `\?`.
    public static let helpLines: [(command: String, description: String)] = [
        ("\\?", "this list"),
        ("\\l", "databases on this server"),
        ("\\dn", "schemas"),
        ("\\dt [pattern]", "tables, optionally matching a pattern"),
        ("\\di [pattern]", "indexes"),
        ("\\d name", "columns, indexes and size of one table"),
        ("\\conninfo", "who and where you are connected as"),
        ("\\x", "expanded output: one field per line"),
        ("\\timing", "report how long each statement took"),
        ("\\clear", "empty the scrollback"),
    ]

    // MARK: - Catalogue queries

    /// A single-quoted SQL literal.
    ///
    /// The console runs what it is given, so this is not a security boundary --
    /// anyone here can type SQL directly. It is here so a table called
    /// `o'brien` produces a working query rather than a syntax error.
    static func literal(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// `shop.orders` becomes a schema and a name; a bare name matches in any
    /// schema on the search path.
    static func split(qualified name: String) -> (schema: String?, table: String) {
        let parts = name.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return (nil, name) }
        return (String(parts[0]), String(parts[1]))
    }

    static let databases = """
        SELECT datname AS name,
               pg_get_userbyid(datdba) AS owner,
               pg_size_pretty(pg_database_size(datname)) AS size
        FROM pg_database
        WHERE datallowconn
        ORDER BY datname
        """

    static let schemas = """
        SELECT nspname AS name, pg_get_userbyid(nspowner) AS owner
        FROM pg_namespace
        WHERE nspname NOT LIKE 'pg\\_%' AND nspname <> 'information_schema'
        ORDER BY nspname
        """

    static let connectionInfo = """
        SELECT current_database() AS database,
               current_user AS "user",
               inet_server_addr()::text AS host,
               inet_server_port() AS port,
               version() AS version
        """

    /// `\\dt`, optionally filtered. The pattern is matched against both the
    /// bare and the qualified name, so `\\dt shop.` and `\\dt orders` both work.
    static func tables(matching pattern: String) -> String {
        let filter = pattern.isEmpty
            ? ""
            : """
              AND (c.relname LIKE \(literal(like(pattern)))
                   OR (n.nspname || '.' || c.relname) LIKE \(literal(like(pattern))))
              """
        return """
            SELECT n.nspname AS schema,
                   c.relname AS name,
                   pg_size_pretty(pg_total_relation_size(c.oid)) AS size,
                   c.reltuples::bigint AS "estimated rows",
                   CASE WHEN c.relkind = 'r' THEN 'table'
                        WHEN c.relkind = 'p' THEN 'partitioned'
                        WHEN c.relkind = 'v' THEN 'view'
                        WHEN c.relkind = 'm' THEN 'materialized'
                        ELSE c.relkind::text END AS kind
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind IN ('r', 'p', 'v', 'm')
              AND n.nspname NOT IN ('pg_catalog', 'information_schema')
              \(filter)
            ORDER BY n.nspname, c.relname
            """
    }

    static func indexes(matching pattern: String) -> String {
        let filter = pattern.isEmpty
            ? ""
            : """
              AND (i.relname LIKE \(literal(like(pattern)))
                   OR t.relname LIKE \(literal(like(pattern)))
                   OR (n.nspname || '.' || i.relname) LIKE \(literal(like(pattern)))
                   OR (n.nspname || '.' || t.relname) LIKE \(literal(like(pattern))))
              """
        return """
            SELECT n.nspname AS schema,
                   i.relname AS name,
                   t.relname AS "on table",
                   pg_size_pretty(pg_relation_size(i.oid)) AS size,
                   x.indisunique AS "unique"
            FROM pg_index x
            JOIN pg_class i ON i.oid = x.indexrelid
            JOIN pg_class t ON t.oid = x.indrelid
            JOIN pg_namespace n ON n.oid = i.relnamespace
            WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
              \(filter)
            ORDER BY n.nspname, t.relname, i.relname
            """
    }

    /// `\\d name`: the columns, with types, nullability and defaults.
    static func describe(_ name: String) -> String {
        let (schema, table) = split(qualified: name)
        let schemaFilter = schema.map { "AND n.nspname = \(literal($0))" }
            ?? "AND pg_catalog.pg_table_is_visible(c.oid)"
        return """
            SELECT a.attname AS column,
                   pg_catalog.format_type(a.atttypid, a.atttypmod) AS type,
                   CASE WHEN a.attnotnull THEN 'not null' ELSE '' END AS nullable,
                   COALESCE(pg_get_expr(d.adbin, d.adrelid), '') AS default,
                   COALESCE(s.n_distinct::text, '') AS "n_distinct",
                   a.attstattarget AS "stats target"
            FROM pg_attribute a
            JOIN pg_class c ON c.oid = a.attrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
            LEFT JOIN pg_stats s ON s.schemaname = n.nspname
                 AND s.tablename = c.relname AND s.attname = a.attname
            WHERE c.relname = \(literal(table))
              AND a.attnum > 0
              AND NOT a.attisdropped
              \(schemaFilter)
            ORDER BY a.attnum
            """
    }

    /// Turns a typed pattern into a `LIKE` pattern.
    ///
    /// `*` and `?` are psql's wildcards. `%` is accepted too, since that is what
    /// SQL taught everybody. An underscore is a letter like any other here --
    /// `order_items` is a name, not a pattern. With no wildcard this matches as
    /// a prefix, which is looser than psql's exact match and more use when you
    /// cannot remember the rest of the name.
    private static func like(_ pattern: String) -> String {
        let hasWildcard = pattern.contains { "%*?".contains($0) }
        let escaped = pattern
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "*", with: "%")
            .replacingOccurrences(of: "?", with: "_")
        return hasWildcard ? escaped : escaped + "%"
    }
}
