import Foundation

/// What one run produced: the plan, and the statement's own output if it was
/// asked for.
public struct ExplainRun: Sendable {
    public let json: String
    public let result: QueryResult?
    /// What `auto_explain` said, when it was asked. For `QueryReport.nested`.
    public var messages: [String] = []
}

/// Rows returned by running the statement itself.
///
/// Not something `EXPLAIN ANALYZE` can provide. It executes the query and
/// throws the output away -- the only thing it hands back is the plan. So these
/// rows come from a *second* execution inside the same rolled-back transaction,
/// which is the honest cost of showing them and the reason it is a setting
/// rather than something that always happens.
public struct QueryResult: Sendable, Hashable {
    public let columns: [String]
    /// A `nil` cell is SQL NULL, which is not the same thing as an empty
    /// string. Postgres draws that distinction and so does the grid.
    public let rows: [[String?]]
    /// True when the statement had more rows than the cap and reading stopped.
    public let isTruncated: Bool
    /// How long the second execution took, in milliseconds.
    public let duration: Double

    public static let empty = QueryResult(
        columns: [], rows: [], isTruncated: false, duration: 0)

    public var isEmpty: Bool { rows.isEmpty }

    /// Column widths in points, sized to their contents.
    ///
    /// A monospaced grid can be measured arithmetically rather than laid out
    /// twice: every glyph is the same width, so the longest string in a column
    /// is its width. Capped at both ends -- a narrow column still needs a
    /// readable header, and one `text` field of prose must not push everything
    /// else off the right edge.
    public var columnWidths: [CGFloat] {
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

    public static let nullPlaceholder = "NULL"

    // MARK: - Paging

    /// Rows are paged in the grid rather than truncated on screen.
    ///
    /// Paging is over what was *fetched*, not over the table: the rows were
    /// collected in one pass inside a transaction that has since been rolled
    /// back, and the connection is closed. Paging on the server would mean
    /// either holding that transaction open across pages -- keeping locks for
    /// as long as someone browses -- or re-running the statement per page.
    /// Neither is worth it, so the fetch cap is the real boundary and the pager
    /// says when it was hit.
    public func pageCount(size: Int) -> Int {
        guard size > 0 else { return 1 }
        return max(1, Int(ceil(Double(rows.count) / Double(size))))
    }

    public func page(_ index: Int, size: Int) -> [(offset: Int, row: [String?])] {
        guard size > 0, !rows.isEmpty else { return [] }
        let start = min(max(0, index) * size, rows.count)
        let end = min(start + size, rows.count)
        return (start..<end).map { (offset: $0, row: rows[$0]) }
    }

    // MARK: - Copying

    /// Rows as tab-separated text: what a spreadsheet and every other SQL tool
    /// expect on the clipboard.
    ///
    /// NULL becomes empty rather than the word "NULL" -- pasting the literal
    /// text into a spreadsheet would turn a missing value into a string that
    /// looks like data.
    public func tabSeparated(rowIndices: [Int], includeHeader: Bool) -> String {
        var lines: [String] = []
        if includeHeader { lines.append(columns.joined(separator: "\t")) }
        for index in rowIndices where rows.indices.contains(index) {
            lines.append(rows[index].map { $0 ?? "" }.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    public var allRowIndices: [Int] { Array(rows.indices) }

    /// Which rows a copy should take: the selection when there is one, the
    /// visible page otherwise.
    ///
    /// The selection is a set, and a set has no order — pasting rows in
    /// whatever order the hash produced would be nonsense, so it is sorted back
    /// into table order here.
    public func copyTargets(selection: Set<Int>, page: [Int]) -> [Int] {
        selection.isEmpty ? page : selection.sorted()
    }
}

/// Why there is nothing in the results tab, when there is nothing.
///
/// Each case is a different situation with a different remedy, and "no rows"
/// shown for all of them would be a lie in three of the four.
public enum QueryResultAbsence: Sendable, Hashable {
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

    public var message: String {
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
