import Foundation
import Logging
import NIOCore
import PostgresNIO
import LoblollyEngine

public enum PostgresServiceError: LocalizedError {
    case emptyStatement
    case noResult
    /// The statement has this many placeholders like `$1`, and was given another
    /// number of values.
    case parameters(Int)
    case autoExplain
    /// The server answered, and refused.
    case server(String)
    /// There was no usable answer.
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .emptyStatement:
            return "There is no statement to explain."
        case .noResult:
            return "The server ran EXPLAIN but returned no rows."
        case .parameters(let count):
            return "The query has \(count) parameter(s), such as $1. Put values in their place to "
                + "explain it."
        case .autoExplain:
            return "Plans inside functions come from auto_explain, which only a superuser may set "
                + "up. Connect as one, and use --role to run the query as somebody else."
        case .server(let message), .unreachable(let message):
            return message
        }
    }
}

/// Runs `EXPLAIN` against a live server.
///
/// Each call opens its own connection and closes it again. A pool would save a
/// few milliseconds on a query that takes hundreds, and one connection per run
/// means a cancelled or wedged EXPLAIN can never poison later ones.
public actor PostgresService {

    private let logger: Logger

    public init() {
        var logger = Logger(label: "dev.loblolly.postgres")
        // PostgresNIO logs every query at debug; that is noise here.
        logger.logLevel = .warning
        self.logger = logger
    }

    // MARK: - Connection

    func withConnection<T: Sendable>(
        _ settings: ConnectionSettings,
        password: String?,
        channel: (any Channel)? = nil,
        body: (PostgresConnection) async throws -> T
    ) async throws -> T {
        let connection: PostgresConnection
        do {
            connection = try await PostgresConnection.connect(
                on: channel?.eventLoop ?? MultiThreadedEventLoopGroup.singleton.next(),
                configuration: settings.configuration(password: password, channel: channel),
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
        return PostgresServiceError.unreachable(text)
    }

    /// Reads a whole result set as strings, with NULL as the empty string.
    ///
    /// Fine for the short answers it is used for and wrong for a grid a person
    /// reads, which is what `PostgresReader` is for.
    private func textRows(
        _ connection: PostgresConnection,
        _ sql: String
    ) async throws -> [[String]] {
        let result = try await reader(connection).read(sql, limit: .max)
        return result.rows.map { $0.map { $0 ?? "" } }
    }

    func reader(_ connection: PostgresConnection) -> PostgresReader {
        PostgresReader(connection: connection, logger: logger)
    }

    /// The statement alone: no `EXPLAIN` of its own, and no semicolon, which is fine
    /// when typed but not inside another `EXPLAIN`.
    static func bareStatement(_ sql: String) -> String {
        SQLInspector.strippingExplain(sql)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingTrailingSemicolons()
    }

    // MARK: - Public API

    public func testConnection(_ settings: ConnectionSettings, password: String?) async throws -> ServerInfo {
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
    /// `parameters` are values for `$1` and on, as Postgres reads them from a
    /// string, with nil for NULL. `nested` has the server report on the statements
    /// inside functions too. It slows the run down, and needs the right to load
    /// `auto_explain`.
    ///
    /// `collectingRows` asks for the statement's output as well. There is no
    /// way to get both from one execution -- `EXPLAIN ANALYZE` runs the query
    /// and discards its rows -- so this runs it a second time. Two consequences
    /// worth knowing: it costs roughly double, and the order matters. The plan
    /// is measured first, because collecting rows first would warm the cache
    /// and quietly flatter every timing in the plan being measured.
    public func explain(
        sql: String,
        options: ExplainOptions,
        settings: ConnectionSettings,
        password: String?,
        parameters: [String?] = [],
        nested: Bool = false,
        collectingRows rowLimit: Int? = nil
    ) async throws -> ExplainRun {
        let statement = Self.bareStatement(sql)
        guard !statement.isEmpty else { throw PostgresServiceError.emptyStatement }
        let count = SQLStatement.parameterCount(in: statement)
        guard count == parameters.count else { throw PostgresServiceError.parameters(count) }

        // Positions are reported in the text as typed, which may itself have
        // started with an EXPLAIN that was taken off.
        let typed = sql.range(of: statement)
            .map { sql.distance(from: sql.startIndex, to: $0.lowerBound) } ?? 0

        let channel = nested ? try await openChannel(settings) : nil
        return try await withConnection(
            settings, password: password, channel: channel
        ) { connection in
            let reader = reader(connection)
            do {
                try await reader.begin("READ WRITE", settings)
                var collector: NoticeCollector?
                if let channel {
                    try await loadAutoExplain(reader)
                    collector = try await NoticeCollector.attach(to: channel)
                }
                try await reader.assumeRole(settings)

                var explain = "EXPLAIN (\(options.clause)) "
                var offset = explain.count - typed
                if parameters.isEmpty {
                    explain += statement
                } else {
                    // The values are for this plan, as they are for an application's
                    // prepared statement the first times that it runs.
                    let prefix = "PREPARE loblolly_query AS "
                    do {
                        try await reader.run(prefix + statement)
                    } catch {
                        throw ShiftedPostgresError(
                            underlying: error, offset: prefix.count - typed)
                    }
                    try await reader.run("SET LOCAL plan_cache_mode = force_custom_plan")
                    let values = parameters.map { $0.map(SQLText.string) ?? "NULL" }
                    explain += "EXECUTE loblolly_query(\(values.joined(separator: ", ")))"
                    // A position in this is not one in what was typed.
                    offset = .max
                }
                let rows: [[String]]
                do {
                    rows = try await textRows(connection, explain)
                } catch {
                    throw ShiftedPostgresError(underlying: error, offset: offset)
                }
                var messages: [String] = []
                if let channel, let collector {
                    messages = try await collector.take(on: channel).map(\.message)
                }

                // FORMAT JSON returns the whole document in a single cell, but
                // join defensively in case that ever changes.
                let json = rows.flatMap { $0 }.joined(separator: "\n")
                guard !json.isEmpty else { throw PostgresServiceError.noResult }

                // Second execution, after the measurement, still inside the
                // transaction that is about to be rolled back.
                var result: QueryResult?
                if let rowLimit, parameters.isEmpty {
                    result = SQLInspector.supportsCursor(statement)
                        ? try await reader.readThroughCursor(statement, limit: rowLimit)
                        : try await reader.read(statement, limit: rowLimit)
                }

                try await reader.run("ROLLBACK")
                return ExplainRun(json: json, result: result, messages: messages)
            } catch {
                try? await reader.run("ROLLBACK")
                throw error
            }
        }
    }

    /// Has `auto_explain` send its reports to this session, whatever it is set to do.
    private func loadAutoExplain(_ reader: PostgresReader) async throws {
        let settings = [
            "auto_explain.log_min_duration = 0", "auto_explain.log_analyze = on",
            "auto_explain.log_buffers = on", "auto_explain.log_verbose = on",
            "auto_explain.log_triggers = on", "auto_explain.log_format = json",
            "auto_explain.log_nested_statements = on", "auto_explain.sample_rate = 1",
            "auto_explain.log_level = notice", "client_min_messages = notice",
        ]
        do {
            try await reader.run("LOAD 'auto_explain'")
            for setting in settings { try await reader.run("SET LOCAL \(setting)") }
        } catch let error as PSQLError where error.serverInfo?[.sqlState] == "42501" {
            throw PostgresServiceError.autoExplain
        }
    }

    private func openChannel(_ settings: ConnectionSettings) async throws -> any Channel {
        do {
            return try await settings.openChannel()
        } catch {
            throw PostgresServiceError.unreachable(
                "Could not reach \(settings.displayTarget): \(error). Check that the server is "
                + "running, and that the user, database and password are correct.")
        }
    }

    /// Slowest statements recorded by `pg_stat_statements`, if it is installed.
    ///
    /// Returns an empty list rather than throwing when the extension is
    /// missing, since it is optional and its absence is not an error.
    public func slowQueries(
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
