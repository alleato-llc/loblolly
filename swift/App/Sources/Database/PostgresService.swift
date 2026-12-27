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
    private static func readable(
        _ error: Error,
        target: String,
        positionOffset: Int = 0
    ) -> Error {
        if let shifted = error as? ShiftedPostgresError {
            return readable(shifted.underlying, target: target, positionOffset: shifted.offset)
        }
        guard let psql = error as? PSQLError else { return error }

        // A server that answered and refused tells us exactly what was wrong.
        if let message = PostgresCellText.serverMessage(
            for: psql, positionOffset: positionOffset) {
            return PostgresServiceError.server(message)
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

    /// Reads a whole result set as strings, with NULL as the empty string.
    ///
    /// Fine for the short answers it is used for and wrong for a grid a person
    /// reads, which is what `PostgresReader` is for.
    private func textRows(
        _ connection: PostgresConnection,
        _ sql: String
    ) async throws -> [[String]] {
        let result = try await PostgresReader(connection: connection, logger: logger)
            .read(sql, limit: .max)
        return result.rows.map { $0.map { $0 ?? "" } }
    }

    private func execute(_ connection: PostgresConnection, _ sql: String) async throws {
        try await PostgresReader(connection: connection, logger: logger).run(sql)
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

                let prefix = "EXPLAIN (\(options.clause)) "
                let rows: [[String]]
                do {
                    rows = try await textRows(connection, prefix + statement)
                } catch {
                    // Report positions in the text as typed, which may itself
                    // have started with an EXPLAIN that was taken off.
                    let typed = sql.range(of: statement)
                        .map { sql.distance(from: sql.startIndex, to: $0.lowerBound) } ?? 0
                    throw ShiftedPostgresError(
                        underlying: error, offset: prefix.count - typed)
                }

                // FORMAT JSON returns the whole document in a single cell, but
                // join defensively in case that ever changes.
                let json = rows.flatMap { $0 }.joined(separator: "\n")
                guard !json.isEmpty else { throw PostgresServiceError.noResult }

                // Second execution, after the measurement, still inside the
                // transaction that is about to be rolled back.
                var result: QueryResult?
                if let rowLimit {
                    let reader = PostgresReader(connection: connection, logger: logger)
                    result = SQLInspector.supportsCursor(statement)
                        ? try await reader.readThroughCursor(statement, limit: rowLimit)
                        : try await reader.read(statement, limit: rowLimit)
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
