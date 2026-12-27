import Foundation

/// What the console does with a statement that changes data.
public enum ConsoleTransactionMode: String, CaseIterable, Identifiable, Sendable {
    /// A transaction opens before the first write and stays open until you
    /// commit or roll it back. The default: an accidental `DELETE` is then a
    /// button press away from never having happened.
    case manual
    /// Every statement stands on its own, the way `psql` behaves by default.
    case autocommit

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .manual:     return "Transaction"
        case .autocommit: return "Auto-commit"
        }
    }

    public var detail: String {
        switch self {
        case .manual:
            return "A write opens a transaction and waits. Nothing is permanent "
                + "until you commit."
        case .autocommit:
            return "Every statement takes effect on its own, as psql does."
        }
    }
}

/// The transaction state as the server reports it, not as the console infers.
public enum ServerTransactionStatus: Sendable, Equatable {
    case none
    case open
    case aborted

    /// Interprets the answer to the `SAVEPOINT` probe.
    ///
    /// The wire protocol reports this after every statement, but the driver
    /// keeps it to itself, so it has to be asked for. `SAVEPOINT` is the one
    /// statement whose outcome differs in all three states, and unlike a
    /// `SELECT` it takes no snapshot. Nil means neither: the session is gone.
    public init?(savepointErrorCode code: String?) {
        switch code {
        case nil:     self = .open
        case "25P01": self = .none      // no_active_sql_transaction
        case "25P02": self = .aborted   // in_failed_sql_transaction
        default:      return nil
        }
    }
}

/// Whether a transaction is open, and whether it is still usable.
///
/// Lives in the engine because getting it wrong commits somebody's `DELETE`:
/// the console decides whether to open a transaction by consulting this, so a
/// state that says "open" when nothing is open is a write with no safety net.
public enum ConsoleTransactionState: Equatable, Sendable {
    case none
    /// Open, and how many statements have run inside it.
    case open(statements: Int)
    /// A statement failed inside the transaction. Postgres then refuses
    /// everything until it is rolled back, so the console says so rather than
    /// letting you type into a session that will reject each line.
    case aborted

    public var isOpen: Bool { self != .none }

    /// Applies a statement that succeeded.
    public mutating func succeeded(_ effect: TransactionEffect) {
        switch effect {
        case .begins:
            // `BEGIN` inside a transaction is a warning, not a new one.
            if !isOpen { self = .open(statements: 0) }
        case .chains:
            self = .open(statements: 0)
        case .commits, .rollsBack:
            self = .none
        case .none:
            if case .open(let count) = self { self = .open(statements: count + 1) }
        }
    }

    /// Corrects the state to what the server says, keeping the count when the
    /// two already agree that a transaction is open.
    public mutating func reconcile(with server: ServerTransactionStatus) {
        switch server {
        case .none:    self = .none
        case .aborted: self = .aborted
        case .open:
            if case .open = self { return }
            self = .open(statements: 0)
        }
    }

    /// Whether the outcome of a statement leaves the state uncertain enough to
    /// ask the server.
    ///
    /// Not after every statement: outside a transaction the probe is an error
    /// in the server's log, and a plain read cannot have changed anything.
    public func needsConfirmation(after effect: TransactionEffect, failed: Bool) -> Bool {
        if failed { return isOpen || effect != .none }
        // Something succeeded in a transaction believed dead, which is what
        // recovering through a savepoint looks like.
        return self == .aborted && effect == .none
    }

    /// Whether `sql` has to be preceded by a `BEGIN`.
    public func needsBegin(before sql: String, mode: ConsoleTransactionMode) -> Bool {
        mode == .manual
            && !isOpen
            && SQLInspector.transactionEffect(sql) == .none
            && SQLInspector.classify(sql).isMutating
            && !SQLInspector.requiresNoTransaction(sql)
    }
}
