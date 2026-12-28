import Foundation
import LoblollyPostgres

/// What the command line asked for.
public struct Invocation: Equatable {
    public enum Source: Equatable {
        /// EXPLAIN JSON, from a path or `-` for standard input.
        case plan(path: String)
        case sql(String)
        /// A statement, from a path or `-`.
        case sqlFile(path: String)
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
    }

    public var source: Source?
    public var connection = ConnectionOptions()
    public var sections = Section.allCases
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
                try setSource(.sqlFile(path: value(for: option, inline: inline)))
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
                try setSource(.plan(path: argument))
            }
        }
    }

    private mutating func setSource(_ new: Source) throws {
        guard source == nil else {
            throw UsageError("Give one plan or one query, not several.")
        }
        source = new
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

        Options:
          -i, --tui          explore the plan instead of printing it
              --only LIST    print some sections: summary,pipeline,plan,stages,findings
              --estimate     plan the query without running it
              --timeout N    give up on a query after N seconds (default 60)
              --light        use the light theme in --tui
              --no-color     plain text (also NO_COLOR, or when piped)
              --rules PATH   take the rules' settings from this file, and not from
                             ~/.config/loblolly/rules.json
              --default-rules
                             apply the rules as they come, whatever a file says
              --help         show this

        Connection, for -c and -f:
          -h HOST, -p PORT, -U USER, -d DATABASE or a postgres:// URL
              --test-db      the test database in docker/
          Anything not given comes from PGHOST, PGPORT, PGUSER, PGPASSWORD,
          PGDATABASE and PGSSLMODE.

        A query is run to be measured, inside a transaction that is always rolled
        back. That undoes its changes to tables, not to sequences.
        """
}

public struct UsageError: Error, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}
