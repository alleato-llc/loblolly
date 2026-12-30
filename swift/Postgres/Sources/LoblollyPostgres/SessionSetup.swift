import Foundation
import NIOCore
import NIOSSL
import PostgresNIO

/// A setting made on the session before a statement runs, as an application does
/// that has policies on its rows.
public struct SessionSetting: Codable, Sendable, Hashable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    /// Reads `app.tenant=7, app.user=3`. Nil if any part is not a name and a value.
    public static func list(_ text: String) -> [SessionSetting]? {
        let parts = text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let settings = parts.map { part -> SessionSetting? in
            guard let equals = part.firstIndex(of: "=") else { return nil }
            let name = part[..<equals].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : SessionSetting(name: name, value: value)
        }
        return settings.contains(nil) ? nil : settings.compactMap { $0 }
    }
}

/// Settings as a form shows and takes them: `app.tenant=7, app.user=3`. A value with
/// a comma in it cannot be written so.
public struct SessionSettingsFormat: ParseableFormatStyle {
    public init() {}

    public func format(_ settings: [SessionSetting]) -> String {
        settings.map { "\($0.name)=\($0.value)" }.joined(separator: ", ")
    }

    public var parseStrategy: Strategy { Strategy() }

    public struct Strategy: ParseStrategy {
        public func parse(_ text: String) throws -> [SessionSetting] {
            guard let settings = SessionSetting.list(text) else {
                throw CocoaError(.formatting)
            }
            return settings
        }
    }
}

extension ConnectionSettings {
    /// The role and the settings for a form, where having none is an empty field.
    public var roleEntry: String {
        get { role ?? "" }
        set { role = newValue.isEmpty ? nil : newValue }
    }

    public var sessionSettingsEntry: [SessionSetting] {
        get { sessionSettings ?? [] }
        set { sessionSettings = newValue.isEmpty ? nil : newValue }
    }

    /// Whether the host is a directory with a Unix socket in it.
    public var isSocket: Bool { host.hasPrefix("/") }

    var socketPath: String { "\(host)/.s.PGSQL.\(port)" }

    var tls: PostgresConnection.Configuration.TLS {
        get throws {
            // A socket leads to this machine, and Postgres offers no TLS on one.
            if isSocket { return .disable }
            switch tlsMode {
            case .disable: return .disable
            case .prefer:  return .prefer(try NIOSSLContext(configuration: .clientDefault))
            case .require: return .require(try NIOSSLContext(configuration: .clientDefault))
            }
        }
    }

    /// `channel` is one opened already, by `openChannel`.
    func configuration(
        password: String?, channel: (any Channel)? = nil
    ) throws -> PostgresConnection.Configuration {
        if let channel {
            var configuration = PostgresConnection.Configuration(
                establishedChannel: channel, tls: try tls,
                username: username, password: password, database: database)
            // The driver did not open this channel, so it does not know the name
            // the certificate has to match.
            // An address is not a name, and is refused as one.
            if !isSocket, (try? SocketAddress(ipAddress: host, port: port)) == nil {
                configuration.options.tlsServerName = host
            }
            return configuration
        }
        if isSocket {
            return PostgresConnection.Configuration(
                unixSocketPath: socketPath,
                username: username, password: password, database: database)
        }
        return PostgresConnection.Configuration(
            host: host, port: port,
            username: username, password: password, database: database, tls: try tls)
    }

    /// Opened here rather than by the driver, which keeps the channel to itself and
    /// drops the messages the server sends beside a result.
    func openChannel() async throws -> any Channel {
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        if isSocket {
            return try await bootstrap.connect(unixDomainSocketPath: socketPath).get()
        }
        return try await bootstrap.connect(host: host, port: port).get()
    }
}

extension PostgresReader {
    /// Opens the transaction a statement is measured in: always one, because
    /// `SET LOCAL` needs it, and rolling it back is what guarantees that `ANALYZE`
    /// leaves nothing behind.
    func begin(_ access: String, _ settings: ConnectionSettings) async throws {
        try await run("BEGIN \(access)")
        try await run(
            "SET LOCAL statement_timeout = '\(max(1, settings.statementTimeoutSeconds))s'")
        let path = settings.searchPath.trimmingCharacters(in: .whitespaces)
        if !path.isEmpty { try await run("SET LOCAL search_path = \(path)") }
        try await apply(settings.sessionSettings ?? [], isLocal: true)
    }

    func apply(_ settings: [SessionSetting], isLocal: Bool) async throws {
        for setting in settings {
            try await run("""
                SELECT set_config(\(SQLText.string(setting.name)), \
                \(SQLText.string(setting.value)), \(isLocal))
                """)
        }
    }

    /// Goes on as the role the settings name. Not part of `begin`, because some of
    /// what comes before the statement needs the rights of the user who connected.
    func assumeRole(_ settings: ConnectionSettings, isLocal: Bool = true) async throws {
        guard let role = settings.role, !role.isEmpty else { return }
        try await run("SET \(isLocal ? "LOCAL " : "")ROLE \(SQLText.name(role))")
    }
}

/// Text put into a statement.
enum SQLText {
    /// E'' reads backslashes the same whatever the server's settings are.
    static func string(_ text: String) -> String {
        "E'" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "''") + "'"
    }

    static func name(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
