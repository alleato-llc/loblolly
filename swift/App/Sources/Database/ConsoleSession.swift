import Foundation
import Logging
import NIOCore
import NIOSSL
import PostgresNIO
import LoblollyEngine

/// What running one console statement produced.
enum ConsoleOutcome: Sendable {
    /// A result set.
    case rows(QueryResult)
    /// A statement with no result set: `CREATE TABLE`, `SET`, `BEGIN`.
    case status(String, duration: Double)
    case failed(String)
}

/// A long-lived connection for the console.
///
/// Deliberately not the one-shot connection `PostgresService` uses. A console
/// is a *session*: `SET work_mem`, `BEGIN`, a temp table, `\timing` -- all of
/// it depends on the next statement landing on the same backend as the last.
/// Reconnecting per statement would silently discard every one of those.
///
/// The other difference is bigger. `PostgresService.explain` always rolls back;
/// this does not. A console that quietly undid your `INSERT` would be worse
/// than one that runs it: you would believe it had worked.
actor ConsoleSession {

    private var connection: PostgresConnection?
    private var currentTarget: String?
    private let logger: Logger

    init() {
        var logger = Logger(label: "dev.loblolly.console")
        logger.logLevel = .warning
        self.logger = logger
    }

    var isConnected: Bool { connection != nil }

    /// Runs one statement, opening the session if it is not already open.
    func run(
        _ sql: String,
        settings: ConnectionSettings,
        password: String?,
        rowLimit: Int
    ) async -> ConsoleOutcome {
        do {
            let connection = try await session(settings: settings, password: password)
            let started = ContinuousClock.now
            let rows = try await connection.query(
                PostgresQuery(unsafeSQL: sql), logger: logger)

            var columns: [String] = []
            var output: [[String?]] = []
            var truncated = false

            for try await row in rows {
                if columns.isEmpty { columns = row.map(\.columnName) }
                guard output.count < rowLimit else {
                    truncated = true
                    break
                }
                output.append(row.map(PostgresCellText.text(from:)))
            }

            let elapsed = Self.milliseconds(since: started)
            guard !columns.isEmpty else {
                return .status("OK", duration: elapsed)
            }
            return .rows(QueryResult(
                columns: columns,
                rows: output,
                isTruncated: truncated,
                duration: elapsed))
        } catch {
            // A failed statement can leave the session in an aborted
            // transaction, where everything after it fails with the same
            // unhelpful message. Postgres's own client tells you; so do we.
            return .failed(PostgresCellText.message(for: error))
        }
    }

    /// Drops the session. The next statement opens a new one.
    func disconnect() async {
        try? await connection?.close()
        connection = nil
        currentTarget = nil
    }

    private func session(
        settings: ConnectionSettings,
        password: String?
    ) async throws -> PostgresConnection {
        // Pointing the app at another server has to move the console with it,
        // or you would be typing at a database you are no longer looking at.
        if let connection, currentTarget == settings.displayTarget, !connection.isClosed {
            return connection
        }
        await disconnect()

        let tls: PostgresConnection.Configuration.TLS
        switch settings.tlsMode {
        case .disable: tls = .disable
        case .prefer:  tls = .prefer(try NIOSSLContext(configuration: .clientDefault))
        case .require: tls = .require(try NIOSSLContext(configuration: .clientDefault))
        }

        let opened = try await PostgresConnection.connect(
            on: MultiThreadedEventLoopGroup.singleton.next(),
            configuration: .init(
                host: settings.host,
                port: settings.port,
                username: settings.username,
                password: password,
                database: settings.database,
                tls: tls),
            id: 2,
            logger: logger)

        let path = settings.searchPath.trimmingCharacters(in: .whitespaces)
        if !path.isEmpty {
            _ = try? await opened.query(
                PostgresQuery(unsafeSQL: "SET search_path = \(path)"), logger: logger)
        }

        connection = opened
        currentTarget = settings.displayTarget
        return opened
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }
}
