import Foundation
import LoblollyEngine

/// Options passed through to `EXPLAIN`.
public struct ExplainOptions: Codable, Sendable, Hashable {
    /// Actually execute the query to collect real timings and row counts.
    public var analyze = true
    public var buffers = true
    public var verbose = true
    public var costs = true
    public var timing = true
    public var settings = true
    /// Postgres 16+. Reports WAL and disk usage for writes.
    public var wal = false

    public init() {}

    /// Renders the option list, always ending in `FORMAT JSON`.
    public var clause: String {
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
        // On by itself with ANALYZE. Without it, this is what reports how long
        // planning took.
        if !analyze { parts.append("SUMMARY") }
        parts.append("FORMAT JSON")
        return parts.joined(separator: ", ")
    }
}
