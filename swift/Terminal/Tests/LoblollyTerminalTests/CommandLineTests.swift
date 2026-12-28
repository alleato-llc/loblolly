import Foundation
import LoblollyPostgres
import Testing
@testable import LoblollyTerminal

@Suite struct InvocationTests {
    @Test func plansAndQueries() throws {
        #expect(try Invocation(arguments: ["plan.json"]).source == .plan(path: "plan.json"))
        #expect(try Invocation(arguments: ["-"]).source == .plan(path: "-"))
        #expect(try Invocation(arguments: ["-c", "SELECT 1"]).source == .sql("SELECT 1"))
        // A value may look like an option, as a query starting with a comment does.
        #expect(try Invocation(arguments: ["-c", "-- hi\nSELECT 1"]).source
            == .sql("-- hi\nSELECT 1"))
        #expect(try Invocation(arguments: ["--file=q.sql"]).source == .sqlFile(path: "q.sql"))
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
        ["--nope"], ["-c"], ["a.json", "b.json"], ["a.json", "-c", "SELECT 1"],
        ["--only", "plan,everything"], ["--timeout", "0"],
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

    @Test func testDatabase() throws {
        #expect(try connect(["--test-db"]).settings.matchesBundledTestDatabase)
    }

    @Test(arguments: [["-p", "99999"], ["-p", "x"], ["-h", "/tmp"], ["-d", "postgres://h/d?sslmode=maybe"]])
    func mistakes(arguments: [String]) {
        #expect(throws: UsageError.self) { try connect(arguments) }
    }
}
