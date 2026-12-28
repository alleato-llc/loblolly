import Foundation
import Logging
import NIOCore
import NIOSSL
import PostgresNIO
import LoblollyEngine

/// What running one console statement produced.
public enum ConsoleOutcome: Sendable {
    /// A result set.
    case rows(QueryResult)
    /// A statement with no result set: `CREATE TABLE`, `SET`, `BEGIN`.
    case status(String, duration: Double)
    case failed(String)
}

/// Whether the session a statement is about to run on is the one before it ran
/// on.
public enum ConsoleReadiness: Sendable, Equatable {
    /// The same backend as last time.
    case same
    /// A new backend. Whatever the last one held -- a transaction, temp tables,
    /// settings -- is gone.
    case opened
    case failed(String)
}

/// A long-lived connection for the console.
///
/// Deliberately not the one-shot connection `PostgresService` uses. A console
/// is a *session*: `SET work_mem`, `BEGIN`, a temp table, `\timing` -- all of
/// it depends on the next statement landing on the same backend as the last.
/// Reconnecting per statement would silently discard every one of those.
///
/// For the same reason, reconnecting is never silent: `prepare` opens the
/// session and says whether it had to, and `run` only uses what is open. A
/// statement meant for a transaction must not land on a fresh connection, where
/// it would commit on its own.
///
/// The other difference is bigger. `PostgresService.explain` always rolls back;
/// this does not. A console that quietly undid your `INSERT` would be worse
/// than one that runs it: you would believe it had worked.
public actor ConsoleSession {

    private var connection: PostgresConnection?
    private var identity: String?
    private let logger: Logger

    public init() {
        var logger = Logger(label: "dev.loblolly.console")
        logger.logLevel = .warning
        self.logger = logger
    }

    public var isConnected: Bool { connection != nil }

    /// Makes sure a session for these settings is open.
    public func prepare(settings: ConnectionSettings, password: String?) async -> ConsoleReadiness {
        // Pointing the app at another server, or another user, has to move the
        // console with it, or you would be typing as somebody you are not.
        if let connection, identity == settings.sessionIdentity, !connection.isClosed {
            return .same
        }
        do {
            await disconnect()
            try await open(settings: settings, password: password)
            return .opened
        } catch {
            return .failed(PostgresCellText.message(for: error))
        }
    }

    /// Runs one statement on the open session.
    ///
    /// `isInTransaction` decides how a `SELECT` is read. A cursor needs a
    /// transaction, so outside one it gets its own, ended before this returns.
    public func run(_ sql: String, isInTransaction: Bool, rowLimit: Int) async -> ConsoleOutcome {
        guard let connection, !connection.isClosed else {
            return .failed("The connection is closed.")
        }
        let reader = PostgresReader(connection: connection, logger: logger)
        do {
            let result: QueryResult
            if !SQLInspector.supportsCursor(sql) {
                result = try await reader.read(sql, limit: rowLimit)
            } else if isInTransaction {
                result = try await reader.readThroughCursor(sql, limit: rowLimit)
            } else {
                try await reader.run("BEGIN")
                do {
                    result = try await reader.readThroughCursor(sql, limit: rowLimit)
                    // Commit, not roll back: a function called from the SELECT
                    // may have written, and in this mode that sticks.
                    try await reader.run("COMMIT")
                } catch {
                    try? await reader.run("ROLLBACK")
                    throw error
                }
            }
            return result.columns.isEmpty
                ? .status("OK", duration: result.duration)
                : .rows(result)
        } catch {
            return .failed(PostgresCellText.message(for: error))
        }
    }

    /// Asks the server whether a transaction is open. Nil when the session is
    /// gone, in which case nothing is.
    public func transactionStatus() async -> ServerTransactionStatus? {
        guard let connection, !connection.isClosed else { return nil }
        let reader = PostgresReader(connection: connection, logger: logger)
        do {
            try await reader.run("SAVEPOINT loblolly_probe")
            try await reader.run("RELEASE SAVEPOINT loblolly_probe")
            return .open
        } catch {
            guard let code = (error as? PSQLError)?.serverInfo?[.sqlState] else { return nil }
            return ServerTransactionStatus(savepointErrorCode: code)
        }
    }

    /// Drops the session. The next statement opens a new one.
    public func disconnect() async {
        try? await connection?.close()
        connection = nil
        identity = nil
    }

    private func open(settings: ConnectionSettings, password: String?) async throws {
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
            try? await PostgresReader(connection: opened, logger: logger)
                .run("SET search_path = \(path)")
        }

        connection = opened
        identity = settings.sessionIdentity
    }
}
