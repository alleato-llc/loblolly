import Foundation

/// What one run produced: the plan, and the statement's own output if it was
/// asked for.
struct ExplainRun: Sendable {
    let json: String
    let result: QueryResult?
}

/// Rows returned by running the statement itself.
///
/// Not something `EXPLAIN ANALYZE` can provide. It executes the query and
/// throws the output away -- the only thing it hands back is the plan. So these
/// rows come from a *second* execution inside the same rolled-back transaction,
/// which is the honest cost of showing them and the reason it is a setting
/// rather than something that always happens.
struct QueryResult: Sendable, Hashable {
    let columns: [String]
    /// A `nil` cell is SQL NULL, which is not the same thing as an empty
    /// string. Postgres draws that distinction and so does the grid.
    let rows: [[String?]]
    /// True when the statement had more rows than the cap and reading stopped.
    let isTruncated: Bool
    /// How long the second execution took, in milliseconds.
    let duration: Double

    static let empty = QueryResult(
        columns: [], rows: [], isTruncated: false, duration: 0)

    var isEmpty: Bool { rows.isEmpty }

    /// Column widths in points, sized to their contents.
    ///
    /// A monospaced grid can be measured arithmetically rather than laid out
    /// twice: every glyph is the same width, so the longest string in a column
    /// is its width. Capped at both ends -- a narrow column still needs a
    /// readable header, and one `text` field of prose must not push everything
    /// else off the right edge.
    var columnWidths: [CGFloat] {
        let glyph: CGFloat = 6.7   // 11pt SF Mono advance
        let padding: CGFloat = 18

        return columns.indices.map { index in
            let longest = rows.reduce(columns[index].count) { widest, row in
                guard index < row.count else { return widest }
                return max(widest, (row[index] ?? Self.nullPlaceholder).count)
            }
            return min(max(CGFloat(longest) * glyph + padding, 56), 340)
        }
    }

    static let nullPlaceholder = "NULL"
}

/// Why there is nothing in the results tab, when there is nothing.
///
/// Each case is a different situation with a different remedy, and "no rows"
/// shown for all of them would be a lie in three of the four.
enum QueryResultAbsence: Sendable, Hashable {
    /// No plan has been run yet.
    case noRun
    /// Plain `EXPLAIN`: the statement was never executed, so there is nothing
    /// to show and running it would defeat the point of not running it.
    case notExecuted
    /// Turned off in settings.
    case notRequested
    /// A statement that writes. Running it a second time to collect rows could
    /// fail on a constraint the first run already satisfied, turning a
    /// successful analysis into an error.
    case statementWrites
    /// It ran and genuinely returned nothing.
    case noRows

    var message: String {
        switch self {
        case .noRun:
            return "Run a query to see its results."
        case .notExecuted:
            return "Plain EXPLAIN does not run the statement, so there are no rows. "
                + "Run EXPLAIN ANALYZE to execute it."
        case .notRequested:
            return "Result rows are switched off in Settings ▸ Running."
        case .statementWrites:
            return "Results are not collected for statements that write. "
                + "Fetching them means running the statement a second time, which "
                + "can fail on a constraint the first run already satisfied."
        case .noRows:
            return "The statement returned no rows."
        }
    }
}
