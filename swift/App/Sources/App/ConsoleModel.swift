import Foundation
import Observation
import LoblollyEngine
import LoblollyPostgres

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
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        guard await prepare(typed: typed, settings: settings, password: password)
        else { return }

        // The state decides whether a write gets a transaction, so before one
        // relies on it, the server confirms it.
        if transaction.isOpen, SQLInspector.classify(sql).isMutating {
            guard await confirmTransaction(typed: typed) else { return }
        }

        // Open a transaction before the first write, and only before a write:
        // holding one open for a `SELECT` would pin a snapshot and keep the
        // session idle-in-transaction for as long as somebody is reading, which
        // buys nothing -- a read has nothing to undo.
        if transaction.needsBegin(before: sql, mode: transactionMode) {
            let opened = await send("BEGIN")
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

        await record(await send(sql), typed: typed,
                     effect: SQLInspector.transactionEffect(sql))
    }

    /// Opens the session if need be. False when the statement must not run.
    ///
    /// A transaction lives and dies with its connection. If the connection is a
    /// new one, the transaction this statement was meant for no longer exists,
    /// and running it anyway would commit it on its own -- so it does not run.
    private func prepare(
        typed: String,
        settings: ConnectionSettings,
        password: String?
    ) async -> Bool {
        let readiness = await session.prepare(
            settings: settings,
            password: password?.isEmpty == false ? password : nil)
        switch readiness {
        case .same:
            return true
        case .opened:
            guard transaction.isOpen else { return true }
            loseTransaction(typed: typed)
            return false
        case .failed(let message):
            transaction = .none
            append(typed, .failure(message), duration: nil)
            return false
        }
    }

    /// Applies an outcome to the scrollback and to the transaction state.
    private func record(
        _ outcome: ConsoleOutcome,
        typed: String,
        effect: TransactionEffect
    ) async {
        let failed: Bool
        switch outcome {
        case .rows(let result):
            append(typed, .rows(result), duration: result.duration)
            failed = false
        case .status(let message, let duration):
            append(typed, .status(message), duration: duration)
            failed = false
        case .failed(let message):
            append(typed, .failure(message), duration: nil)
            failed = true
        }

        let needsConfirmation = transaction.needsConfirmation(after: effect, failed: failed)
        if !failed { transaction.succeeded(effect) }
        if needsConfirmation { _ = await confirmTransaction(typed: nil) }
    }

    /// Replaces what the console believes with what the server says. False when
    /// a transaction it believed in turned out to be gone and `typed` was about
    /// to rely on it.
    private func confirmTransaction(typed: String?) async -> Bool {
        let wasOpen = transaction.isOpen
        guard let status = await session.transactionStatus() else {
            if wasOpen { loseTransaction(typed: typed) }
            return false
        }
        transaction.reconcile(with: status)
        if let typed, wasOpen, !transaction.isOpen {
            loseTransaction(typed: typed)
            return false
        }
        return true
    }

    private func loseTransaction(typed: String?) {
        transaction = .none
        append(typed ?? "", .failure(
            "The open transaction is gone: its connection was closed or changed, and "
            + "the server rolled it back."
            + (typed == nil ? "" : " This statement was not run.")),
            duration: nil)
    }

    private func send(_ sql: String) async -> ConsoleOutcome {
        await session.run(
            sql, isInTransaction: transaction.isOpen, rowLimit: Self.rowLimit)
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
        guard transaction.isOpen, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        let sql = commit ? "COMMIT" : "ROLLBACK"
        guard await prepare(typed: sql, settings: settings, password: password),
              await confirmTransaction(typed: sql) else { return }

        let before = transaction
        switch await send(sql) {
        case .failed(let message):
            append(sql, .failure(message), duration: nil)
            _ = await confirmTransaction(typed: nil)
        default:
            transaction = .none
            append(sql, .status(Self.summary(ofEnding: before, commit: commit)), duration: nil)
        }
    }

    private static func summary(
        ofEnding transaction: ConsoleTransactionState,
        commit: Bool
    ) -> String {
        // `COMMIT` on a failed transaction succeeds and rolls back.
        guard commit, case .open(let count) = transaction else {
            return "Rolled back. Nothing from that transaction was kept."
        }
        return "Committed \(count) statement\(count == 1 ? "" : "s")."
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
