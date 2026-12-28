import Foundation

/// The steps a statement goes through on the server, with the time for each.
///
/// Planning and execution come with the plan. The three before them do not:
/// Postgres only reports those through its `log_parser_stats` setting, which is
/// why `ServerStatistics` exists and why they are often missing.
public struct QueryPipeline: Sendable, Hashable {

    public enum Step: String, CaseIterable, Sendable, Hashable, Identifiable {
        case parse, analyse, rewrite, plan, execute

        public var id: String { rawValue }

        public var label: String { rawValue.capitalized }

        public var explanation: String {
            switch self {
            case .parse:
                return "Checks the syntax and turns the text into a tree. No table is looked at."
            case .analyse:
                return "Looks up every table, column, type and function the statement names. "
                    + "Unknown names fail here."
            case .rewrite:
                return "Expands views and applies rules and row-level security policies."
            case .plan:
                return "Works out ways to run the statement, estimates the cost of each from "
                    + "the table statistics, and keeps the cheapest."
            case .execute:
                return "Runs the chosen plan. The Nodes and Stages views take this step apart."
            }
        }
    }

    public struct Entry: Sendable, Hashable, Identifiable {
        public let step: Step
        /// Milliseconds, or nil when it was not measured.
        public let duration: Double?
        /// Share of the time that was measured, 0...1.
        public let share: Double

        public var id: String { step.id }
    }

    public let entries: [Entry]
    /// Why some steps have no time, when they have none.
    public let note: String?

    public init(document: ExplainDocument, statistics: ServerStatistics = .notCollected) {
        var measured: [Step: Double] = [:]
        measured[.plan] = document.planningTime
        measured[.execute] = document.executionTime

        switch statistics {
        case .measured(let parse, let analyse, let rewrite):
            measured[.parse] = parse
            measured[.analyse] = analyse
            measured[.rewrite] = rewrite
            note = "Parse, analyse and rewrite were measured in a separate session, "
                + "so they are not part of this run's total."
        case .unavailable(let reason):
            note = reason
        case .notCollected:
            note = "A saved plan records planning and execution only. Run the query "
                + "against a server to time the steps before them."
        }

        let total = measured.values.reduce(0, +)
        entries = Step.allCases.map { step in
            Entry(
                step: step, duration: measured[step],
                share: total > 0 ? (measured[step] ?? 0) / total : 0)
        }
    }
}

/// What the server said about the steps before planning.
public enum ServerStatistics: Sendable, Hashable {
    /// Milliseconds for each.
    case measured(parse: Double, analyse: Double, rewrite: Double)
    /// Asked for, and not given.
    case unavailable(String)
    /// Never asked for, as with a plan from a file.
    case notCollected

    /// Reads the messages a server sends with `log_parser_stats` on, while it
    /// runs a `PREPARE` of the statement.
    ///
    /// `PREPARE` is itself a statement, so it is analysed and rewritten first,
    /// in no time at all, and the one inside it second. The last message of each
    /// kind is therefore the one that counts.
    public init(notices: [ServerNotice]) {
        func last(_ title: String) -> Double? {
            notices.last { $0.message == title }.flatMap { Self.elapsed(in: $0.detail) }
        }
        guard let parse = last("PARSER STATISTICS"),
              let analyse = last("PARSE ANALYSIS STATISTICS"),
              let rewrite = last("REWRITER STATISTICS")
        else {
            self = .unavailable("The server did not report times for parse, analyse and rewrite.")
            return
        }
        self = .measured(parse: parse, analyse: analyse, rewrite: rewrite)
    }

    /// The figure in `0.000147 s user, 0.000147 s system, 0.000294 s elapsed`,
    /// in milliseconds. The line after it, in brackets, is the session's total.
    static func elapsed(in detail: String) -> Double? {
        guard let end = detail.range(of: " s elapsed") else { return nil }
        let digits = detail[..<end.lowerBound].reversed().prefix { $0.isNumber || $0 == "." }
        return Double(String(digits.reversed())).map { $0 * 1_000 }
    }
}
