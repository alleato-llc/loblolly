import Foundation
import LoblollyEngine

/// What the command line asked for.
public struct Invocation {
    public enum Source: Equatable {
        /// EXPLAIN JSON, or reports, from paths or `-` for standard input.
        case plans(paths: [String])
        case sql(String)
        /// Statements, from paths or `-`.
        case sqlFiles(paths: [String])
    }

    public enum Section: String, CaseIterable {
        case summary, pipeline, plan, stages, findings
    }

    /// Where the rules' settings come from.
    public enum RulesSource: Equatable {
        /// `~/.config/loblolly/rules.json`, if there is one.
        case usualFile
        case file(path: String)
        /// As they come, whatever a file says.
        case defaults
    }

    /// The parts of the connection given as options. The rest comes from the
    /// environment; see `Connection`.
    public struct ConnectionOptions: Equatable {
        public var host: String?
        public var port: String?
        public var user: String?
        /// A name or a `postgres://` URL, as with `psql -d`.
        public var database: String?
        public var useTestDatabase = false
        public var role: String?
        /// `name=value`, as given.
        public var settings: [String] = []
    }

    public var source: Source?
    public var connection = ConnectionOptions()
    public var sections = Section.allCases
    /// Whether `--only` picked them.
    public var hasSections = false
    /// Values for `$1`, or for sqlc's `@name`. Nil is NULL.
    public var parameters: [(name: String, value: String?)] = []
    public var parametersFile: String?
    public var nested = false
    public var foreignKeys = false
    public var json = false
    public var baseline: String?
    public var failOn: Severity?
    public var order = QueryReport.Order.severity
    public var interactive = false
    public var analyze = true
    public var timeoutSeconds = 60
    public var color = true
    public var lightTheme = false
    public var showHelp = false
    public var rules = RulesSource.usualFile

    public init(arguments: [String]) throws {
        var rest = arguments[...]

        func value(for option: String, inline: String?) throws -> String {
            if let inline { return inline }
            guard let next = rest.popFirst() else {
                throw UsageError("\(option) needs a value.")
            }
            return next
        }

        while let argument = rest.popFirst() {
            var option = argument
            var inline: String?
            if argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") {
                option = String(argument[..<equals])
                inline = String(argument[argument.index(after: equals)...])
            }

            switch option {
            case "--help", "-?": showHelp = true
            case "--tui", "-i": interactive = true
            case "--estimate": analyze = false
            case "--no-color": color = false
            case "--light": lightTheme = true
            case "--default-rules": try setRules(.defaults)
            case "--rules": try setRules(.file(path: value(for: option, inline: inline)))
            case "--test-db": connection.useTestDatabase = true
            case "-c", "--command":
                try setSource(.sql(value(for: option, inline: inline)))
            case "-f", "--file":
                try setSource(.sqlFiles(paths: [value(for: option, inline: inline)]))
            case "--param":
                let given = try value(for: option, inline: inline)
                let parts = given.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                parameters.append((String(parts[0]), parts.count > 1 ? String(parts[1]) : nil))
            case "--params": parametersFile = try value(for: option, inline: inline)
            case "--nested": nested = true
            case "--foreign-keys": foreignKeys = true
            case "--json": json = true
            case "--baseline": baseline = try value(for: option, inline: inline)
            case "--fail-on":
                failOn = try Self.choice(
                    value(for: option, inline: inline), for: option,
                    from: Severity.allCases, called: \.name)
            case "--sort":
                order = try Self.choice(
                    value(for: option, inline: inline), for: option,
                    from: QueryReport.Order.allCases, called: \.rawValue)
            case "--role": connection.role = try value(for: option, inline: inline)
            case "--set":
                try connection.settings.append(value(for: option, inline: inline))
            case "-h", "--host": connection.host = try value(for: option, inline: inline)
            case "-p", "--port": connection.port = try value(for: option, inline: inline)
            case "-U", "--username": connection.user = try value(for: option, inline: inline)
            case "-d", "--dbname": connection.database = try value(for: option, inline: inline)
            case "--timeout":
                guard let seconds = Int(try value(for: option, inline: inline)), seconds > 0 else {
                    throw UsageError("--timeout needs a whole number of seconds.")
                }
                timeoutSeconds = seconds
            case "--only":
                hasSections = true
                sections = try value(for: option, inline: inline).split(separator: ",").map {
                    guard let section = Section(rawValue: String($0)) else {
                        throw UsageError(
                            "There is no section called \"\($0)\". Choose from "
                            + Section.allCases.map(\.rawValue).joined(separator: ", ") + ".")
                    }
                    return section
                }
            default:
                guard argument == "-" || !argument.hasPrefix("-") else {
                    throw UsageError("Unknown option \(argument).")
                }
                try setSource(.plans(paths: [argument]))
            }
        }
        try checkCombinations()
    }

    private func checkCombinations() throws {
        let conflicts = [
            (nested && !analyze, "--nested", "--estimate"),
            (json && interactive, "--json", "--tui"),
            (json && hasSections, "--json", "--only"),
            (baseline != nil && interactive, "--baseline", "--tui"),
            (baseline != nil && hasSections, "--baseline", "--only"),
            (foreignKeys && interactive, "--foreign-keys", "--tui"),
            (foreignKeys && baseline != nil, "--foreign-keys", "--baseline"),
            (foreignKeys && source != nil, "--foreign-keys", "a plan or a query"),
        ]
        if let (_, one, other) = conflicts.first(where: \.0) {
            throw UsageError("\(one) does not go with \(other).")
        }
    }

    private static func choice<T>(
        _ text: String, for option: String, from choices: [T], called name: (T) -> String
    ) throws -> T {
        guard let choice = choices.first(where: { name($0) == text }) else {
            throw UsageError(
                "\(option) cannot be \(text). Choose from "
                + choices.map(name).joined(separator: ", ") + ".")
        }
        return choice
    }

    private mutating func setSource(_ new: Source) throws {
        switch (source, new) {
        case (nil, _): source = new
        case (.plans(let paths), .plans(let more)): source = .plans(paths: paths + more)
        case (.sqlFiles(let paths), .sqlFiles(let more)): source = .sqlFiles(paths: paths + more)
        default: throw UsageError("Give plans, files with -f, or one query with -c.")
        }
    }

    private mutating func setRules(_ new: RulesSource) throws {
        guard rules == .usualFile else {
            throw UsageError("Give --rules or --default-rules once, and not both.")
        }
        rules = new
    }

    static let help = """
        loblolly: read a Postgres query plan in the terminal

        Usage:
          loblolly [options] plan.json       a saved plan (EXPLAIN ... FORMAT JSON)
          loblolly [options] < plan.json     the same, from standard input
          loblolly [options] -c SQL          run a query and explain it
          loblolly [options] -f query.sql    the same, from a file, or - for stdin
          loblolly [options] --foreign-keys  list the foreign keys that have no index

        Several plans or files, directories of them, and files with several
        statements give a summary with the worst first.

        Options:
          -i, --tui          explore the plan instead of printing it
              --only LIST    print some sections: summary,pipeline,plan,stages,findings
              --estimate     plan the query without running it
              --timeout N    give up on a query after N seconds (default 60)
              --param NAME=VALUE
                             a value for $1, or for sqlc's @NAME; without the = it
                             is NULL; may be repeated
              --params PATH  take values from this file:
                             {"GetOrder": {"1": 42}, "tenant": 7}
              --nested       report on the statements inside functions too; needs a
                             superuser, and slows the query down
              --json         print JSON
              --baseline PATH
                             compare with an earlier run: a report written with
                             --json, or a plan
              --fail-on SEVERITY
                             end with status 3 on a finding this bad or worse, or
                             with --baseline on a new one: note, low, moderate,
                             high, critical
              --sort BY      severity (default), pages or time
              --light        use the light theme in --tui
              --no-color     plain text (also NO_COLOR, or when piped)
              --rules PATH   take the rules' settings from this file, and not from
                             ~/.config/loblolly/rules.json
              --default-rules
                             apply the rules as they come, whatever a file says
              --help         show this

        Connection, for -c and -f:
          -h HOST, -p PORT, -U USER, -d DATABASE or a postgres:// URL
              --role NAME    run the query as this role, with SET ROLE
              --set NAME=VALUE
                             set this before the query, for its transaction only;
                             may be repeated
              --test-db      the test database in docker/
          Anything not given comes from PGHOST, PGPORT, PGUSER, PGPASSWORD,
          PGDATABASE and PGSSLMODE, and a password from ~/.pgpass. A host that
          starts with a slash is the directory of a Unix socket.

        A query is run to be measured, inside a transaction that is always rolled
        back. That undoes its changes to tables, not to sequences.

        Ends with 0, or 1 if something failed, 2 for a mistake in the command line,
        and 3 if --fail-on found something.
        """
}

public struct UsageError: Error, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}
