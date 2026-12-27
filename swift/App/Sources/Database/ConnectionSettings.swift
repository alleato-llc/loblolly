import Foundation
import Security
import LoblollyEngine

/// How to negotiate TLS with the server.
enum TLSMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case disable
    case prefer
    case require

    var id: String { rawValue }

    var label: String {
        switch self {
        case .disable: return "Disable"
        case .prefer:  return "Prefer"
        case .require: return "Require"
        }
    }

    var detail: String {
        switch self {
        case .disable: return "Plain TCP. Fine for a local container."
        case .prefer:  return "Use TLS if the server offers it."
        case .require: return "Refuse to connect without TLS."
        }
    }
}

/// Everything needed to reach a Postgres server, minus the password (which
/// lives in the Keychain).
struct ConnectionSettings: Codable, Sendable, Hashable, Identifiable {
    var id: UUID = UUID()
    var name: String = "Local test database"
    var host: String = "localhost"
    var port: Int = 55432
    var database: String = "loblolly"
    var username: String = "loblolly"
    var tlsMode: TLSMode = .disable
    /// Applied as `statement_timeout` so a runaway EXPLAIN ANALYZE cannot hang
    /// the app indefinitely.
    var statementTimeoutSeconds: Int = 60
    /// `search_path` to set on connect, so unqualified names resolve the way
    /// they do in the user's own session.
    var searchPath: String = "shop, public"

    /// Matches the container defined in docker/docker-compose.yml.
    static let testDatabase = ConnectionSettings()

    /// The password baked into docker-compose.yml. Only ever used for the local
    /// throwaway container; real connections keep their password in the Keychain.
    static let testPassword = "loblolly"

    /// True when this still points at the bundled test container.
    var matchesBundledTestDatabase: Bool {
        host == ConnectionSettings.testDatabase.host
            && port == ConnectionSettings.testDatabase.port
            && database == ConnectionSettings.testDatabase.database
            && username == ConnectionSettings.testDatabase.username
    }

    var displayTarget: String { "\(host):\(port)/\(database)" }

    /// What makes a console session this connection's and not another's.
    var sessionIdentity: String { "\(keychainAccount)#\(tlsMode.rawValue)" }

    /// Keychain account key. Tied to the identity of the server, not to `id`,
    /// so renaming a connection does not orphan its password.
    var keychainAccount: String { "\(username)@\(host):\(port)/\(database)" }
}
