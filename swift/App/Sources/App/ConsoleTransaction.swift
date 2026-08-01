import Foundation

/// What the console does with a statement that changes data.
enum ConsoleTransactionMode: String, CaseIterable, Identifiable, Sendable {
    /// A transaction opens before the first write and stays open until you
    /// commit or roll it back. The default: an accidental `DELETE` is then a
    /// button press away from never having happened.
    case manual
    /// Every statement stands on its own, the way `psql` behaves by default.
    case autocommit

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual:     return "Transaction"
        case .autocommit: return "Auto-commit"
        }
    }

    var detail: String {
        switch self {
        case .manual:
            return "A write opens a transaction and waits. Nothing is permanent "
                + "until you commit."
        case .autocommit:
            return "Every statement takes effect on its own, as psql does."
        }
    }
}

/// Whether a transaction is open, and whether it is still usable.
enum ConsoleTransactionState: Equatable, Sendable {
    case none
    /// Open, and how many statements have run inside it.
    case open(statements: Int)
    /// A statement failed inside the transaction. Postgres then refuses
    /// everything until it is rolled back, so the console says so rather than
    /// letting you type into a session that will reject each line.
    case aborted

    var isOpen: Bool { self != .none }
}
