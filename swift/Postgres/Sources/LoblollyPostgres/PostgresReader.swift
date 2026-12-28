import Foundation
import Logging
import NIOCore
import PostgresNIO
import LoblollyEngine

/// Runs one statement and collects its rows, up to a limit.
struct PostgresReader {
    let connection: PostgresConnection
    let logger: Logger

    private static let shapeCursor = "loblolly_shape"
    private static let rowsCursor = "loblolly_rows"

    /// Runs the statement as it stands.
    ///
    /// The limit bounds what is kept, not what the server sends: abandoning a
    /// result part-way still means receiving the rest of it. Use
    /// `readThroughCursor` for anything that could be large.
    func read(_ sql: String, limit: Int) async throws -> QueryResult {
        let started = ContinuousClock.now
        let rows = try await connection.query(PostgresQuery(unsafeSQL: sql), logger: logger)
        // From the row description, not the first row: a result with no rows
        // still has columns.
        let columns = rows.columns.map(\.name)

        var output: [[String?]] = []
        var truncated = false
        for try await row in rows {
            guard output.count < limit else {
                truncated = true
                break
            }
            output.append(row.map(PostgresCellText.text(from:)))
        }
        return QueryResult(
            columns: columns, rows: output, isTruncated: truncated,
            duration: Self.milliseconds(since: started))
    }

    /// Reads a `SELECT` through a cursor. Requires an open transaction.
    ///
    /// Two things need the cursor. The limit becomes real, because the server
    /// only produces the rows that are fetched. And the column types are known
    /// before anything runs, so those with no faithful client-side rendering
    /// can be cast to `text` by the server: its output is right by definition
    /// for `interval`, `timestamptz` in the session's zone, and types this app
    /// has never heard of.
    func readThroughCursor(_ sql: String, limit: Int) async throws -> QueryResult {
        let started = ContinuousClock.now
        let statement = sql.trimmingTrailingSemicolons()
        let declare = "DECLARE \(Self.shapeCursor) NO SCROLL CURSOR FOR "
        do {
            try await run(declare + statement)
        } catch {
            throw ShiftedPostgresError(underlying: error, offset: declare.count)
        }

        // Fetching nothing still describes the columns.
        let shape = Array(try await query("FETCH FORWARD 0 FROM \(Self.shapeCursor)").columns)
        let needsServerText = shape.contains {
            !PostgresBinaryText.exactTypes.contains($0.dataType.rawValue)
        }

        var cursor = Self.shapeCursor
        if needsServerText {
            let names = shape.indices.map { "c\($0)" }
            let selected = zip(shape, names).map { column, name in
                PostgresBinaryText.exactTypes.contains(column.dataType.rawValue)
                    ? name : "\(name)::text"
            }
            // The newlines keep a trailing `--` comment from swallowing the
            // closing parenthesis.
            try await run("""
                DECLARE \(Self.rowsCursor) NO SCROLL CURSOR FOR
                SELECT \(selected.joined(separator: ", "))
                FROM (
                \(statement)
                ) AS loblolly(\(names.joined(separator: ", ")))
                """)
            try await run("CLOSE \(Self.shapeCursor)")
            cursor = Self.rowsCursor
        }

        // One more than the limit is how a cut-off result is told from one that
        // happened to be exactly that long.
        let fetched = try await read("FETCH FORWARD \(limit + 1) FROM \(cursor)", limit: limit)
        try await run("CLOSE \(cursor)")
        return QueryResult(
            columns: shape.map(\.name), rows: fetched.rows,
            isTruncated: fetched.isTruncated, duration: Self.milliseconds(since: started))
    }

    /// Runs a statement whose output does not matter.
    func run(_ sql: String) async throws {
        for try await _ in try await query(sql) {}
    }

    private func query(_ sql: String) async throws -> PostgresRowSequence {
        try await connection.query(PostgresQuery(unsafeSQL: sql), logger: logger)
    }

    /// `components` splits into whole seconds *and* a fractional remainder, so
    /// both terms are needed: attoseconds alone reports 2.5s as 500ms.
    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }
}

extension String {
    /// Removes trailing `;` and whitespace, which neither `EXPLAIN` nor
    /// `DECLARE` will accept.
    func trimmingTrailingSemicolons() -> String {
        var result = self
        while let last = result.last, last == ";" || last.isWhitespace {
            result.removeLast()
        }
        return result
    }
}
