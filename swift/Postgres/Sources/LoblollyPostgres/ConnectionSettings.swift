import Foundation
import Security
import LoblollyEngine

/// How to negotiate TLS with the server.
public enum TLSMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case disable
    case prefer
    case require

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .disable: return "Disable"
        case .prefer:  return "Prefer"
        case .require: return "Require"
        }
    }

    public var detail: String {
        switch self {
        case .disable: return "Plain TCP. Fine for a local container."
        case .prefer:  return "Use TLS if the server offers it."
        case .require: return "Refuse to connect without TLS."
        }
    }
}

/// Everything needed to reach a Postgres server, minus the password (which
/// lives in the Keychain).
public struct ConnectionSettings: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID = UUID()
    public var name: String = "Local test database"
    /// A name, an address, or the directory a Unix socket is in.
    public var host: String = "localhost"
    public var port: Int = 55432
    public var database: String = "loblolly"
    public var username: String = "loblolly"
    public var tlsMode: TLSMode = .disable
    /// Applied as `statement_timeout` so a runaway EXPLAIN ANALYZE cannot hang
    /// the app indefinitely.
    public var statementTimeoutSeconds: Int = 60
    /// `search_path` to set on connect, so unqualified names resolve the way
    /// they do in the user's own session.
    public var searchPath: String = "shop, public"
    /// The role to run statements as. Nil, or empty, stays the user who connected.
    /// Optional, as is the next: what was saved before there was one has none.
    public var role: String?
    public var sessionSettings: [SessionSetting]?

    public init() {}

    /// Matches the container defined in docker/docker-compose.yml.
    public static let testDatabase = ConnectionSettings()

    /// The password baked into docker-compose.yml. Only ever used for the local
    /// throwaway container; real connections keep their password in the Keychain.
    public static let testPassword = "loblolly"

    /// True when this still points at the bundled test container.
    public var matchesBundledTestDatabase: Bool {
        host == ConnectionSettings.testDatabase.host
            && port == ConnectionSettings.testDatabase.port
            && database == ConnectionSettings.testDatabase.database
            && username == ConnectionSettings.testDatabase.username
    }

    public var displayTarget: String { "\(host):\(port)/\(database)" }

    /// What makes a console session this connection's and not another's.
    public var sessionIdentity: String {
        let settings = (sessionSettings ?? []).map { "\($0.name)=\($0.value)" }
        return ([keychainAccount, tlsMode.rawValue, role ?? ""] + settings)
            .joined(separator: "#")
    }

    /// Keychain account key. Tied to the identity of the server, not to `id`,
    /// so renaming a connection does not orphan its password.
    public var keychainAccount: String { "\(username)@\(host):\(port)/\(database)" }
}
