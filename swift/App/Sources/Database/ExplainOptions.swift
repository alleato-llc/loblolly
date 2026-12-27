import Foundation
import LoblollyEngine

/// Options passed through to `EXPLAIN`.
struct ExplainOptions: Codable, Sendable, Hashable {
    /// Actually execute the query to collect real timings and row counts.
    var analyze = true
    var buffers = true
    var verbose = true
    var costs = true
    var timing = true
    var settings = true
    /// Postgres 16+. Reports WAL and disk usage for writes.
    var wal = false

    /// Renders the option list, always ending in `FORMAT JSON`.
    var clause: String {
        var parts: [String] = []
        if analyze  { parts.append("ANALYZE")  }
        if verbose  { parts.append("VERBOSE")  }
        // Postgres turns COSTS and TIMING on by itself, so leaving them out of
        // the list does not turn them off.
        if !costs   { parts.append("COSTS OFF") }
        if buffers  { parts.append("BUFFERS")  }
        // TIMING and WAL are only meaningful alongside ANALYZE.
        if analyze, !timing { parts.append("TIMING OFF") }
        if analyze, wal    { parts.append("WAL")    }
        if settings { parts.append("SETTINGS") }
        parts.append("FORMAT JSON")
        return parts.joined(separator: ", ")
    }
}
