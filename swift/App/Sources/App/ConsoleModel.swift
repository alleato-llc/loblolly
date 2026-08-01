import Foundation
import Observation
import LoblollyEngine

/// One thing that happened in the console, in order.
struct ConsoleEntry: Identifiable, Sendable {
    enum Body: Sendable {
        case rows(QueryResult)
        case status(String)
        case failure(String)
        case help
    }

    let id: Int
    /// What was typed, as typed.
    let command: String
    let body: Body
    let duration: Double?
}

/// The console's state: the scrollback, the history, the transaction, and the
/// session.
///
/// The analyzer always rolls back; this does not. A console that quietly undid
/// your work would be worse than one that does it -- you would believe the
/// `INSERT` had happened. What the console offers instead is the choice of
/// *when* it becomes permanent, and by default that is a decision you make
/// rather than one made for you.
@MainActor
@Observable
final class ConsoleModel {

    private(set) var entries: [ConsoleEntry] = []
    private(set) var isRunning = false
    /// One field per line, for rows too wide to read across.
    var isExpanded = false
    var reportsTiming = true

    var transactionMode: ConsoleTransactionMode
    private(set) var transaction: ConsoleTransactionState = .none

    /// Switching mode mid-transaction would leave work in limbo, so it waits.
    var canChangeMode: Bool { !transaction.isOpen }

    init(defaultMode: ConsoleTransactionMode = .manual) {
        transactionMode = defaultMode
    }

    /// Everything typed this session, newest last. Up and Down walk it.
    private(set) var history: [String] = []
    private var historyCursor: Int?

    private let session = ConsoleSession()
    private var nextID = 0

    /// Enough to fill the pane several times over without holding a table in
    /// memory. The console is for looking, not for exporting.
    private static let rowLimit = 500

    // MARK: - Running

    func run(_ input: String, settings: ConnectionSettings, password: String?) async {
        let command = ConsoleParser.parse(input)
        guard command != .empty else { return }

        remember(input)

        switch command {
        case .empty:
            return
        case .clear:
            entries = []
            return
        case .help:
            append(input, .help, duration: nil)
            return
        case .toggle(let toggle):
            apply(toggle, typed: input)
            return
        case .unknown(let name):
            append(input, .failure(
                "\\\(name) is not a console command. \\? lists the ones that are."),
                duration: nil)
            return
        case .sql(let sql):
            await execute(sql, typed: input, settings: settings, password: password)
        case .catalogue(let sql, let label):
            await execute(sql, typed: label, settings: settings, password: password)
        }
    }

    private func execute(
        _ sql: String,
        typed: String,
        settings: ConnectionSettings,
        password: String?
    ) async {
        let effect = SQLInspector.transactionEffect(sql)

        // Open a transaction before the first write, and only before a write:
        // holding one open for a `SELECT` would pin a snapshot and keep the
        // session idle-in-transaction for as long as somebody is reading, which
        // buys nothing -- a read has nothing to undo.
        if transactionMode == .manual,
           !transaction.isOpen,
           effect == .none,
           SQLInspector.classify(sql).isMutating {
            let opened = await send("BEGIN", settings: settings, password: password)
            guard case .status = opened else {
                // Could not open one: report it and do not run the write
                // unprotected, which is the opposite of what was asked for.
                append("BEGIN", .failure(describe(opened)), duration: nil)
                return
            }
            transaction = .open(statements: 0)
            append("BEGIN", .status(
                "Transaction open. Nothing is permanent until you commit."),
                duration: nil)
        }

        let outcome = await send(sql, settings: settings, password: password)
        record(outcome, typed: typed, effect: effect)
    }

    /// Applies an outcome to the scrollback and to the transaction state.
    private func record(
        _ outcome: ConsoleOutcome,
        typed: String,
        effect: TransactionEffect
    ) {
        switch outcome {
        case .rows(let result):
            append(typed, .rows(result), duration: result.duration)
            advance(effect)
        case .status(let message, let duration):
            append(typed, .status(message), duration: duration)
            advance(effect)
        case .failed(let message):
            append(typed, .failure(message), duration: nil)
            // Postgres refuses every later statement in a failed transaction,
            // so the pane has to stop offering Commit and start insisting on a
            // roll back.
            if transaction.isOpen { transaction = .aborted }
        }
    }

    private func advance(_ effect: TransactionEffect) {
        switch effect {
        case .begins:
            transaction = .open(statements: 0)
        case .commits, .rollsBack:
            transaction = .none
        case .none:
            if case .open(let count) = transaction {
                transaction = .open(statements: count + 1)
            }
        }
    }

    private func send(
        _ sql: String,
        settings: ConnectionSettings,
        password: String?
    ) async -> ConsoleOutcome {
        isRunning = true
        defer { isRunning = false }
        return await session.run(
            sql,
            settings: settings,
            password: password?.isEmpty == false ? password : nil,
            rowLimit: Self.rowLimit)
    }

    private func describe(_ outcome: ConsoleOutcome) -> String {
        if case .failed(let message) = outcome { return message }
        return "Could not open a transaction."
    }

    // MARK: - Committing

    /// Ends the open transaction, one way or the other.
    func finish(
        commit: Bool,
        settings: ConnectionSettings,
        password: String?
    ) async {
        guard transaction.isOpen else { return }
        let sql = commit ? "COMMIT" : "ROLLBACK"
        let outcome = await send(sql, settings: settings, password: password)

        switch outcome {
        case .failed(let message):
            append(sql, .failure(message), duration: nil)
            // A failed COMMIT has already rolled the transaction back; a failed
            // ROLLBACK means the session is gone. Either way nothing is open.
            transaction = .none
        default:
            let statements: Int
            if case .open(let count) = transaction { statements = count } else { statements = 0 }
            transaction = .none
            append(sql, .status(commit
                ? "Committed \(statements) statement\(statements == 1 ? "" : "s")."
                : "Rolled back. Nothing from that transaction was kept."),
                duration: nil)
        }
    }

    private func apply(_ toggle: ConsoleToggle, typed: String) {
        switch toggle {
        case .expanded:
            isExpanded.toggle()
            append(typed, .status(
                "Expanded display is \(isExpanded ? "on" : "off")."), duration: nil)
        case .timing:
            reportsTiming.toggle()
            append(typed, .status(
                "Timing is \(reportsTiming ? "on" : "off")."), duration: nil)
        }
    }

    private func append(_ command: String, _ body: ConsoleEntry.Body, duration: Double?) {
        entries.append(ConsoleEntry(
            id: nextID, command: command, body: body, duration: duration))
        nextID += 1
    }

    func clear() { entries = [] }

    func disconnect() async {
        let hadTransaction = transaction.isOpen
        await session.disconnect()
        transaction = .none
        append("", .status(hadTransaction
            ? "Disconnected. The open transaction was rolled back by the server, "
                + "since closing a connection abandons it."
            : "Disconnected. The next statement opens a new session."),
            duration: nil)
    }

    // MARK: - History

    private func remember(_ input: String) {
        historyCursor = nil
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, history.last != trimmed else { return }
        history.append(trimmed)
    }

    /// The previous entry, or nil at the start of history.
    func previousInHistory() -> String? {
        guard !history.isEmpty else { return nil }
        let next = (historyCursor ?? history.count) - 1
        guard next >= 0 else { return nil }
        historyCursor = next
        return history[next]
    }

    /// The next entry, or an empty string when walking back off the end --
    /// which is how a shell returns you to a blank prompt.
    func nextInHistory() -> String? {
        guard let cursor = historyCursor else { return nil }
        let next = cursor + 1
        guard next < history.count else {
            historyCursor = nil
            return ""
        }
        historyCursor = next
        return history[next]
    }
}
