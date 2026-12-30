import Foundation
import LoblollyPostgres

/// Where to connect, worked out the way `psql` does: options first, then the
/// URL, then the environment, then the defaults.
struct Connection {
    let settings: ConnectionSettings
    var password: String?

    init(
        options: Invocation.ConnectionOptions,
        environment: [String: String],
        timeoutSeconds: Int
    ) throws {
        var settings = ConnectionSettings()
        settings.statementTimeoutSeconds = timeoutSeconds
        settings.role = options.role
        settings.sessionSettings = try options.settings.map { text in
            guard let equals = text.firstIndex(of: "="), equals > text.startIndex else {
                throw UsageError("--set needs a name and a value, as in --set app.tenant=7.")
            }
            return SessionSetting(
                name: String(text[..<equals]), value: String(text[text.index(after: equals)...]))
        }

        if options.useTestDatabase {
            self.settings = settings
            password = ConnectionSettings.testPassword
            return
        }

        var url: URLComponents?
        var database = options.database
        if let text = database, text.hasPrefix("postgres://") || text.hasPrefix("postgresql://") {
            guard let parsed = URLComponents(string: text) else {
                throw UsageError("That connection URL could not be read.")
            }
            url = parsed
            let path = parsed.path.drop { $0 == "/" }
            database = path.isEmpty ? nil : String(path)
        }
        func parameter(_ name: String) -> String? {
            url?.queryItems?.first { $0.name == name }?.value
        }
        func nonEmpty(_ text: String?) -> String? { text?.isEmpty == false ? text : nil }

        settings.host = options.host ?? nonEmpty(parameter("host"))
            ?? nonEmpty(url?.host) ?? nonEmpty(environment["PGHOST"])
            ?? "localhost"

        let port = options.port ?? url?.port.map(String.init) ?? nonEmpty(environment["PGPORT"])
            ?? "5432"
        guard let number = Int(port), (1...65_535).contains(number) else {
            throw UsageError("\(port) is not a port number.")
        }
        settings.port = number

        settings.username = options.user ?? nonEmpty(url?.user) ?? nonEmpty(environment["PGUSER"])
            ?? NSUserName()
        settings.database = database ?? nonEmpty(environment["PGDATABASE"]) ?? settings.username
        settings.tlsMode = try Self.tlsMode(
            parameter("sslmode") ?? nonEmpty(environment["PGSSLMODE"]) ?? "prefer")
        // The server's own, as in any other session. The default is the test
        // database's.
        settings.searchPath = ""

        self.settings = settings
        password = url?.password ?? environment["PGPASSWORD"]
    }

    /// Certificates are always checked once TLS is in use, so the stricter modes
    /// are all `require` here.
    private static func tlsMode(_ name: String) throws -> TLSMode {
        switch name {
        case "disable": return .disable
        case "allow", "prefer": return .prefer
        case "require", "verify-ca", "verify-full": return .require
        default: throw UsageError("\(name) is not an sslmode.")
        }
    }
}
