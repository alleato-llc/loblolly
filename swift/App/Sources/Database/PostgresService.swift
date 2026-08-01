import Foundation
import Logging
import NIOCore
import NIOSSL
import PostgresNIO
import LoblollyEngine

enum PostgresServiceError: LocalizedError {
    case emptyStatement
    case noResult
    case server(String)

    var errorDescription: String? {
        switch self {
        case .emptyStatement:
            return "There is no statement to explain."
        case .noResult:
            return "The server ran EXPLAIN but returned no rows."
        case .server(let message):
            return message
        }
    }
}

/// Runs `EXPLAIN` against a live server.
///
/// Each call opens its own connection and closes it again. A pool would save a
/// few milliseconds on a query that takes hundreds, and one connection per run
/// means a cancelled or wedged EXPLAIN can never poison later ones.
actor PostgresService {

    private let logger: Logger

    init() {
        var logger = Logger(label: "dev.loblolly.postgres")
        // PostgresNIO logs every query at debug; that is noise here.
        logger.logLevel = .warning
        self.logger = logger
    }

    // MARK: - Connection

    private func configuration(
        for settings: ConnectionSettings,
        password: String?
    ) throws -> PostgresConnection.Configuration {
        let tls: PostgresConnection.Configuration.TLS
        switch settings.tlsMode {
        case .disable:
            tls = .disable
        case .prefer:
            tls = .prefer(try NIOSSLContext(configuration: .clientDefault))
        case .require:
            tls = .require(try NIOSSLContext(configuration: .clientDefault))
        }

        return PostgresConnection.Configuration(
            host: settings.host,
            port: settings.port,
            username: settings.username,
            password: password,
            database: settings.database,
            tls: tls)
    }

    private func withConnection<T: Sendable>(
        _ settings: ConnectionSettings,
        password: String?,
        body: (PostgresConnection) async throws -> T
    ) async throws -> T {
        let connection: PostgresConnection
        do {
            connection = try await PostgresConnection.connect(
                on: MultiThreadedEventLoopGroup.singleton.next(),
                configuration: try configuration(for: settings, password: password),
                id: 1,
                logger: logger)
        } catch {
            throw Self.readable(error, target: settings.displayTarget)
        }

        do {
            let result = try await body(connection)
            try? await connection.close()
            return result
        } catch {
            try? await connection.close()
            throw Self.readable(error, target: settings.displayTarget)
        }
    }

    /// Turns a `PSQLError` into something worth showing a person.
    ///
    /// `PSQLError`'s own `localizedDescription` is the useless generic
    /// "operation couldn't be completed (error 1)", while everything that
    /// matters -- the server's message, detail and hint, or the underlying
    /// socket failure -- sits in fields that have to be read out explicitly.
    private static func readable(_ error: Error, target: String) -> Error {
        guard let psql = error as? PSQLError else { return error }

        // A server that answered and refused tells us exactly what was wrong.
        if let info = psql.serverInfo {
            var parts: [String] = []
            if let severity = info[.severity] { parts.append(severity + ":") }
            if let message = info[.message] { parts.append(message) }
            if let detail = info[.detail] { parts.append("— " + detail) }
            if let hint = info[.hint] { parts.append("Hint: " + hint) }
            if let position = info[.position] { parts.append("(at character \(position))") }
            if !parts.isEmpty {
                return PostgresServiceError.server(parts.joined(separator: " "))
            }
        }

        // Otherwise we never got a usable answer: connection or auth level.
        var text = "Could not reach \(target): \(psql.code)"
        if let underlying = psql.underlying {
            text += " (\(underlying))"
        }
        text += ". Check that the server is running, and that the user, database "
            + "and password are correct."
        return PostgresServiceError.server(text)
    }

    /// Reads a whole result set as strings.
    ///
    /// Values are pulled straight out of each cell's bytes rather than decoded
    /// through `PostgresDecodable`, because `EXPLAIN (FORMAT JSON)` returns the
    /// `json` type and the String decoder rejects that OID. Reading the raw
    /// bytes works for every text-encoded type the app asks for.
    private func textRows(
        _ connection: PostgresConnection,
        _ sql: String
    ) async throws -> [[String]] {
        let rows = try await connection.query(
            PostgresQuery(unsafeSQL: sql), logger: logger)

        var output: [[String]] = []
        for try await row in rows {
            var values: [String] = []
            for cell in row {
                if var buffer = cell.bytes,
                   let text = buffer.readString(length: buffer.readableBytes) {
                    values.append(text)
                } else {
                    values.append("")
                }
            }
            output.append(values)
        }
        return output
    }

    /// The same, but keeping column names and telling NULL apart from `''`.
    ///
    /// `textRows` flattens both to an empty string, which is fine for the
    /// single-cell answers it is used for and wrong for a grid a person reads.
    /// Reading stops at `limit`; the sequence is streamed, so a table with a
    /// million rows costs the first `limit` of them rather than all of them.
    private func resultSet(
        _ connection: PostgresConnection,
        _ sql: String,
        limit: Int
    ) async throws -> QueryResult {
        let started = ContinuousClock.now
        let rows = try await connection.query(
            PostgresQuery(unsafeSQL: sql), logger: logger)

        var columns: [String] = []
        var output: [[String?]] = []
        var truncated = false

        for try await row in rows {
            if columns.isEmpty {
                columns = row.map(\.columnName)
            }
            guard output.count < limit else {
                truncated = true
                break
            }
            output.append(row.map(Self.text(from:)))
        }

        // `components` splits into whole seconds *and* a fractional remainder,
        // so both terms are needed: attoseconds alone reports a 2.5s query as
        // 500ms.
        let elapsed = (ContinuousClock.now - started).components
        let milliseconds = Double(elapsed.seconds) * 1_000
            + Double(elapsed.attoseconds) / 1e15
        return QueryResult(
            columns: columns,
            rows: output,
            isTruncated: truncated,
            duration: milliseconds)
    }

    /// One cell as text, or nil for SQL NULL.
    ///
    /// The bytes cannot simply be read as a string. PostgresNIO asks for the
    /// *binary* wire format wherever a type supports it, so a `bigint` arrives
    /// as eight raw bytes and rendering them as characters produces mojibake --
    /// which is exactly what the first version of this did to every numeric
    /// column. Each type therefore has to be decoded as itself.
    ///
    /// `EXPLAIN (FORMAT JSON)` is unaffected and keeps its own reader: `json`
    /// has no binary format, so those bytes really are text.
    private static func text(from cell: PostgresCell) -> String? {
        guard cell.bytes != nil else { return nil }

        switch cell.dataType {
        case .int2:
            return (try? cell.decode(Int16.self)).map(String.init)
        case .int4:
            return (try? cell.decode(Int32.self)).map(String.init)
        case .int8:
            return (try? cell.decode(Int64.self)).map(String.init)
        case .float4:
            return (try? cell.decode(Float.self)).map { "\($0)" }
        case .float8:
            return (try? cell.decode(Double.self)).map { "\($0)" }
        case .numeric:
            return (try? cell.decode(Decimal.self)).map { "\($0)" }
        case .bool:
            // `t` / `f`, as psql prints them.
            return (try? cell.decode(Bool.self)).map { $0 ? "t" : "f" }
        case .uuid:
            return (try? cell.decode(UUID.self))?.uuidString.lowercased()
        case .date, .timestamp, .timestamptz:
            // Formatted here rather than through a shared formatter: an
            // ISO8601DateFormatter is not Sendable, and this runs off the main
            // actor.
            return (try? cell.decode(Date.self)).map {
                $0.formatted(.iso8601.year().month().day()
                    .dateTimeSeparator(.space)
                    .time(includingFractionalSeconds: false))
            }
        case .bytea:
            return (try? cell.decode([UInt8].self))
                .map { "\\x" + $0.map { String(format: "%02x", $0) }.joined() }
        default:
            // Text, varchar, json, enums, arrays, and anything the server sends
            // in text format because it has no binary encoding.
            guard var buffer = cell.bytes else { return nil }
            return buffer.readString(length: buffer.readableBytes)
        }
    }


    private func execute(_ connection: PostgresConnection, _ sql: String) async throws {
        _ = try await textRows(connection, sql)
    }

    // MARK: - Public API

    func testConnection(_ settings: ConnectionSettings, password: String?) async throws -> ServerInfo {
        try await withConnection(settings, password: password) { connection in
            let rows = try await textRows(connection, """
                SELECT version(),
                       current_database(),
                       current_user,
                       current_setting('work_mem'),
                       current_setting('shared_buffers'),
                       current_setting('track_io_timing')
                """)
            guard let row = rows.first, row.count >= 6 else {
                throw PostgresServiceError.noResult
            }
            return ServerInfo(
                version: row[0],
                currentDatabase: row[1],
                currentUser: row[2],
                workMem: row[3],
                sharedBuffers: row[4],
                trackIOTiming: row[5] == "on")
        }
    }

    /// Runs `EXPLAIN`, and optionally the statement itself, in one transaction.
    ///
    /// When `options.analyze` is set the statement genuinely executes, so the
    /// whole thing runs inside a transaction that is *always* rolled back.
    /// That makes it safe to analyze an UPDATE or DELETE: the plan and the real
    /// timings come back, and the rows are restored.
    ///
    /// `collectingRows` asks for the statement's output as well. There is no
    /// way to get both from one execution -- `EXPLAIN ANALYZE` runs the query
    /// and discards its rows -- so this runs it a second time. Two consequences
    /// worth knowing: it costs roughly double, and the order matters. The plan
    /// is measured first, because collecting rows first would warm the cache
    /// and quietly flatter every timing in the plan being measured.
    func explain(
        sql: String,
        options: ExplainOptions,
        settings: ConnectionSettings,
        password: String?,
        collectingRows rowLimit: Int? = nil
    ) async throws -> ExplainRun {
        let statement = SQLInspector
            .strippingExplain(sql)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            // A trailing semicolon is fine when typed, but not inside EXPLAIN.
            .trimmingTrailingSemicolons()

        guard !statement.isEmpty else { throw PostgresServiceError.emptyStatement }

        return try await withConnection(settings, password: password) { connection in
            // Always open a transaction: SET LOCAL needs one, and rolling back
            // is what guarantees ANALYZE cannot leave changes behind.
            try await execute(connection, "BEGIN READ WRITE")

            do {
                let timeout = max(1, settings.statementTimeoutSeconds)
                try await execute(
                    connection, "SET LOCAL statement_timeout = '\(timeout)s'")

                let path = settings.searchPath.trimmingCharacters(in: .whitespaces)
                if !path.isEmpty {
                    try await execute(connection, "SET LOCAL search_path = \(path)")
                }

                let rows = try await textRows(
                    connection, "EXPLAIN (\(options.clause)) \(statement)")

                // FORMAT JSON returns the whole document in a single cell, but
                // join defensively in case that ever changes.
                let json = rows.flatMap { $0 }.joined(separator: "\n")
                guard !json.isEmpty else { throw PostgresServiceError.noResult }

                // Second execution, after the measurement, still inside the
                // transaction that is about to be rolled back.
                var result: QueryResult?
                if let rowLimit {
                    result = try await resultSet(connection, statement, limit: rowLimit)
                }

                try await execute(connection, "ROLLBACK")
                return ExplainRun(json: json, result: result)
            } catch {
                try? await execute(connection, "ROLLBACK")
                throw error
            }
        }
    }

    /// Slowest statements recorded by `pg_stat_statements`, if it is installed.
    ///
    /// Returns an empty list rather than throwing when the extension is
    /// missing, since it is optional and its absence is not an error.
    func slowQueries(
        settings: ConnectionSettings,
        password: String?,
        limit: Int = 20
    ) async throws -> [SlowQuery] {
        try await withConnection(settings, password: password) { connection in
            let installed = try await textRows(connection, """
                SELECT 1 FROM pg_extension WHERE extname = 'pg_stat_statements'
                """)
            guard !installed.isEmpty else { return [] }

            let rows = try await textRows(connection, """
                SELECT query, calls, total_exec_time, mean_exec_time, rows
                FROM pg_stat_statements
                WHERE query NOT ILIKE '%pg_stat_statements%'
                  AND query NOT ILIKE 'EXPLAIN%'
                  AND calls > 0
                ORDER BY total_exec_time DESC
                LIMIT \(max(1, limit))
                """)

            return rows.compactMap { row in
                guard row.count >= 5 else { return nil }
                return SlowQuery(
                    sql: row[0],
                    calls: Int(row[1]) ?? 0,
                    totalTime: Double(row[2]) ?? 0,
                    meanTime: Double(row[3]) ?? 0,
                    rows: Int(row[4]) ?? 0)
            }
        }
    }
}

private extension String {
    /// Removes trailing `;` and whitespace, which `EXPLAIN` will not accept.
    func trimmingTrailingSemicolons() -> String {
        var result = self
        while let last = result.last, last == ";" || last.isWhitespace {
            result.removeLast()
        }
        return result
    }
}
