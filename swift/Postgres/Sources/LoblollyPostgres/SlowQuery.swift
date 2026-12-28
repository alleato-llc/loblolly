import Foundation

/// A row from `pg_stat_statements`.
public struct SlowQuery: Identifiable, Sendable, Hashable {
    public var id: String { sql }
    public let sql: String
    public let calls: Int
    public let totalTime: Double
    public let meanTime: Double
    public let rows: Int
}
