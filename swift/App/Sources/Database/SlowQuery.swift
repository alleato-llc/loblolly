import Foundation

/// A row from `pg_stat_statements`.
struct SlowQuery: Identifiable, Sendable, Hashable {
    var id: String { sql }
    let sql: String
    let calls: Int
    let totalTime: Double
    let meanTime: Double
    let rows: Int
}
