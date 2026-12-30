import Foundation
import LoblollyEngine
import LoblollyPostgres
import Testing
@testable import LoblollyTerminal

@Suite struct InvocationTests {
    @Test func plansAndQueries() throws {
        #expect(try Invocation(arguments: ["plan.json", "b.json"]).source
            == .plans(paths: ["plan.json", "b.json"]))
        #expect(try Invocation(arguments: ["-"]).source == .plans(paths: ["-"]))
        #expect(try Invocation(arguments: ["-c", "SELECT 1"]).source == .sql("SELECT 1"))
        // A value may look like an option, as a query starting with a comment does.
        #expect(try Invocation(arguments: ["-c", "-- hi\nSELECT 1"]).source
            == .sql("-- hi\nSELECT 1"))
        #expect(try Invocation(arguments: ["--file=q.sql", "-f", "r.sql"]).source
            == .sqlFiles(paths: ["q.sql", "r.sql"]))
        #expect(try Invocation(arguments: []).source == nil)
    }

    @Test func options() throws {
        let invocation = try Invocation(arguments: [
            "--tui", "--estimate", "--timeout", "5", "--only", "plan,stages", "x.json",
        ])
        #expect(invocation.interactive)
        #expect(!invocation.analyze)
        #expect(invocation.timeoutSeconds == 5)
        #expect(invocation.sections == [.plan, .stages])
    }

    @Test(arguments: [
        ["--nope"], ["-c"], ["a.json", "-f", "b.sql"], ["a.json", "-c", "SELECT 1"],
        ["-c", "SELECT 1", "-c", "SELECT 2"],
        ["--only", "plan,everything"], ["--timeout", "0"],
        ["--fail-on", "awful", "a.json"], ["--sort", "name", "a.json"],
        ["--json", "--tui", "a.json"], ["--nested", "--estimate", "-c", "SELECT 1"],
        ["--foreign-keys", "a.json"], ["--baseline", "a.json", "--only", "plan", "b.json"],
        ["--rules"], ["--rules", "r.json", "--default-rules"],
    ])
    func mistakes(arguments: [String]) {
        #expect(throws: UsageError.self) { try Invocation(arguments: arguments) }
    }
}

@Suite struct ConnectionTests {
    private func connect(
        _ arguments: [String], _ environment: [String: String] = [:]
    ) throws -> Connection {
        try Connection(
            options: Invocation(arguments: arguments).connection,
            environment: environment, timeoutSeconds: 60)
    }

    @Test func optionsBeatTheURLWhichBeatsTheEnvironment() throws {
        let connection = try connect(
            ["-d", "postgres://url:se%40cret@url.example:6000/urldb?sslmode=require", "-p", "7000"],
            ["PGHOST": "env.example", "PGPORT": "1", "PGUSER": "env", "PGPASSWORD": "env"])
        #expect(connection.settings.host == "url.example")
        #expect(connection.settings.port == 7000)
        #expect(connection.settings.username == "url")
        #expect(connection.settings.database == "urldb")
        #expect(connection.settings.tlsMode == .require)
        #expect(connection.password == "se@cret")
    }

    @Test func environmentAndDefaults() throws {
        let fromEnvironment = try connect([], ["PGHOST": "h", "PGUSER": "u", "PGPASSWORD": "p"])
        #expect(fromEnvironment.settings.displayTarget == "h:5432/u")
        #expect(fromEnvironment.password == "p")

        let bare = try connect([])
        #expect(bare.settings.host == "localhost")
        #expect(bare.settings.port == 5432)
        #expect(bare.settings.tlsMode == .prefer)
        // The app's default is the test database's schema, which is nobody else's.
        #expect(bare.settings.searchPath.isEmpty)
        #expect(bare.password == nil)
    }

    @Test func aSocketIsADirectory() throws {
        for arguments in [
            ["-h", "/tmp"], ["-d", "postgres:///d?host=/tmp"], ["-d", "postgres://%2Ftmp/d"],
        ] {
            let settings = try connect(arguments).settings
            #expect(settings.host == "/tmp")
            #expect(settings.isSocket)
        }
    }

    @Test func theSession() throws {
        let given = ["--role", "api", "--set", "app.tenant=7", "--set", "a.b=c=d"]
        for arguments in [given, given + ["--test-db"]] {
            let settings = try connect(arguments).settings
            #expect(settings.role == "api")
            #expect(settings.sessionSettings == [
                SessionSetting(name: "app.tenant", value: "7"),
                SessionSetting(name: "a.b", value: "c=d"),
            ])
        }
    }

    @Test func testDatabase() throws {
        #expect(try connect(["--test-db"]).settings.matchesBundledTestDatabase)
    }

    @Test(arguments: [["-p", "99999"], ["-p", "x"], ["--set", "novalue"], ["--set", "=x"],
                      ["-d", "postgres://h/d?sslmode=maybe"]])
    func mistakes(arguments: [String]) {
        #expect(throws: UsageError.self) { try connect(arguments) }
    }
}

@Suite struct RulesFileTests {
    @Test func theUsualFileMayBeMissingAndOneAskedForMayNot() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("loblolly-rules-\(UUID().uuidString)")
        let config = home.appendingPathComponent(".config/loblolly")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = config.appendingPathComponent("rules.json")
        func read(_ source: Invocation.RulesSource) throws -> RuleSettings {
            try RulesFile.settings(source, environment: ["HOME": home.path])
        }

        #expect(try read(.usualFile) == RuleSettings())
        #expect(throws: RulesFileError.self) { try read(.file(path: "/no/such/file")) }

        try #"{"off": ["hotspot"]}"#.write(to: file, atomically: true, encoding: .utf8)
        #expect(try read(.usualFile).isOff(.hotspot))
        #expect(try read(.defaults) == RuleSettings())

        try #"{"of": []}"#.write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: RulesFileError.self) { try read(.usualFile) }
    }

    @Test func theConfigDirectoryHasToBeAbsolute() {
        #expect(RulesFile.usualPath(["HOME": "/home/me", "XDG_CONFIG_HOME": "/etc/me"])
            == "/etc/me/loblolly/rules.json")
        #expect(RulesFile.usualPath(["HOME": "/home/me", "XDG_CONFIG_HOME": "me"])
            == "/home/me/.config/loblolly/rules.json")
        #expect(RulesFile.usualPath([:]) == nil)
    }
}

@Suite struct PasswordFileTests {
    private func password(_ file: String, host: String = "db", mode: Int = 0o600) throws -> String? {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("loblolly-pgpass-\(UUID().uuidString)").path
        FileManager.default.createFile(
            atPath: path, contents: Data(file.utf8), attributes: [.posixPermissions: mode])
        defer { try? FileManager.default.removeItem(atPath: path) }
        var settings = ConnectionSettings()
        (settings.host, settings.port) = (host, 5432)
        (settings.database, settings.username) = ("shop", "me")
        return try PasswordFile.password(for: settings, environment: ["PGPASSFILE": path])
    }

    @Test func theFirstLineThatMatchesWins() throws {
        let file = "# db:5432:shop:me:comment\r\nother:5432:shop:me:no\r\ndb:5432:*:me:yes\r\n*:*:*:*:late"
        #expect(try password(file) == "yes")
        #expect(try password(file, host: "elsewhere") == "late")
        for miss in ["db:5433:shop:me:no", "db:5432:shop:me:", "nonsense", ""] {
            #expect(try password(miss) == nil)
        }
    }

    @Test func escapesAndSockets() throws {
        #expect(try password(#"\:\:1:5432:shop:me:a\:b\\c"#, host: "::1") == #"a:b\c"#)
        let file = "localhost:*:*:*:usual\n/srv/pg:*:*:*:own"
        #expect(try password(file, host: "/tmp") == "usual")
        #expect(try password(file, host: "/srv/pg") == "own")
    }

    @Test func aFileOthersCanReadIsRefused() throws {
        #expect(throws: PasswordFile.Problem.self) { try password("*:*:*:*:x", mode: 0o644) }
        #expect(try PasswordFile.password(for: ConnectionSettings(), environment: [:]) == nil)
    }
}
