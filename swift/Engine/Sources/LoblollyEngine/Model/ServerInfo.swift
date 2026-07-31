import Foundation

/// Facts about a connected server.
///
/// Lives in `Model` rather than next to the connection code so it carries no
/// PostgresNIO dependency — which keeps the parsing below reachable from the
/// test target, and out of the settings view where it used to live.
public struct ServerInfo: Sendable, Hashable {
    /// The full `version()` banner, e.g.
    /// "PostgreSQL 17.10 (Debian 17.10-1.pgdg13+1) on aarch64-unknown-linux-gnu…".
    public let version: String
    public let currentDatabase: String
    public let currentUser: String
    public let workMem: String
    public let sharedBuffers: String
    /// Whether `track_io_timing` is on. Without it, EXPLAIN reports no I/O
    /// timings and the I/O diagnostics stay silent.
    public let trackIOTiming: Bool

    /// Spelled out because a public struct's memberwise initialiser is
    /// internal, and the connection layer in the app constructs these.
    public init(
        version: String,
        currentDatabase: String,
        currentUser: String,
        workMem: String,
        sharedBuffers: String,
        trackIOTiming: Bool
    ) {
        self.version = version
        self.currentDatabase = currentDatabase
        self.currentUser = currentUser
        self.workMem = workMem
        self.sharedBuffers = sharedBuffers
        self.trackIOTiming = trackIOTiming
    }

    /// Just the product and release, e.g. "PostgreSQL 17.10".
    ///
    /// The banner continues with the build platform and compiler, which is
    /// several lines of noise in a settings row.
    public var shortVersion: String {
        let words = version.split(separator: " ", omittingEmptySubsequences: true)
        guard !words.isEmpty else { return version }
        return words.prefix(2).joined(separator: " ")
    }
}
