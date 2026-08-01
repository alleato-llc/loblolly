import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Console commands")
struct ConsoleCommandTests {

    @Test("Anything not starting with a backslash is SQL")
    func plainSQL() {
        #expect(ConsoleParser.parse("SELECT 1") == .sql("SELECT 1"))
        #expect(ConsoleParser.parse("  SELECT 1  ") == .sql("SELECT 1"))
        // A statement that merely mentions a backslash is still SQL.
        #expect(ConsoleParser.parse("SELECT 'a\\b'") == .sql("SELECT 'a\\b'"))
    }

    @Test("Blank input is not a command")
    func blank() {
        #expect(ConsoleParser.parse("") == .empty)
        #expect(ConsoleParser.parse("   \n  ") == .empty)
    }

    @Test("Toggles and help are recognised", arguments: [
        ("\\x", ConsoleCommand.toggle(.expanded)),
        ("\\timing", ConsoleCommand.toggle(.timing)),
        ("\\?", ConsoleCommand.help),
        ("\\h", ConsoleCommand.help),
        ("\\clear", ConsoleCommand.clear),
    ])
    func simpleCommands(input: String, expected: ConsoleCommand) {
        #expect(ConsoleParser.parse(input) == expected)
    }

    @Test("An unrecognised command says so rather than reaching the server")
    func unknown() {
        #expect(ConsoleParser.parse("\\nope") == .unknown("nope"))
        #expect(ConsoleParser.parse("\\") == .unknown(""))
    }

    /// The label is what the scrollback shows. Showing the generated
    /// catalogue query instead would bury what the person actually typed.
    @Test("Catalogue commands keep the typed text as their label")
    func labels() {
        guard case .catalogue(let sql, let label) = ConsoleParser.parse("\\dt shop.") else {
            Issue.record("expected a catalogue command")
            return
        }
        #expect(label == "\\dt shop.")
        #expect(sql.contains("pg_class"))
        #expect(sql.contains("shop."))
    }

    @Test("A bare pattern matches as a prefix, the way psql does")
    func prefixMatching() {
        guard case .catalogue(let sql, _) = ConsoleParser.parse("\\dt order") else {
            Issue.record("expected a catalogue command")
            return
        }
        #expect(sql.contains("'order%'"))
    }

    @Test("An explicit wildcard is left alone")
    func explicitWildcard() {
        guard case .catalogue(let sql, _) = ConsoleParser.parse("\\dt %items") else {
            Issue.record("expected a catalogue command")
            return
        }
        #expect(sql.contains("'%items'"))
        #expect(!sql.contains("'%items%'"))
    }

    /// Not a security boundary -- the console runs whatever SQL you type -- but
    /// a table whose name contains a quote should produce a working query
    /// rather than a syntax error.
    @Test("Quotes in an identifier are escaped, not passed through")
    func quoting() {
        #expect(ConsoleParser.literal("o'brien") == "'o''brien'")

        guard case .catalogue(let sql, _) = ConsoleParser.parse("\\d o'brien") else {
            Issue.record("expected a catalogue command")
            return
        }
        #expect(sql.contains("'o''brien'"))
    }

    @Test("A qualified name is split into schema and table")
    func qualifiedNames() {
        let qualified = ConsoleParser.split(qualified: "shop.orders")
        #expect(qualified.schema == "shop")
        #expect(qualified.table == "orders")

        let bare = ConsoleParser.split(qualified: "orders")
        #expect(bare.schema == nil)
        #expect(bare.table == "orders")
    }

    @Test("Describing a qualified table filters by schema, a bare one by visibility")
    func describeScoping() {
        #expect(ConsoleParser.describe("shop.orders").contains("n.nspname = 'shop'"))
        #expect(ConsoleParser.describe("orders").contains("pg_table_is_visible"))
    }

    /// The catalogue queries are the one place the console builds SQL itself,
    /// so they have to at least be shaped like statements.
    @Test("Every generated query is a single SELECT with no stray semicolons")
    func generatedShape() {
        let queries = [
            ConsoleParser.databases,
            ConsoleParser.schemas,
            ConsoleParser.connectionInfo,
            ConsoleParser.tables(matching: ""),
            ConsoleParser.tables(matching: "shop"),
            ConsoleParser.indexes(matching: ""),
            ConsoleParser.describe("shop.orders"),
        ]
        for sql in queries {
            #expect(sql.hasPrefix("SELECT"), "not a SELECT: \(sql.prefix(40))")
            #expect(!sql.contains(";"), "a semicolon would end the statement early")
        }
    }

    @Test("Help lists every command the parser answers to")
    func helpIsComplete() {
        let documented = Set(ConsoleParser.helpLines.map {
            String($0.command.dropFirst().prefix { $0 != " " })
        })
        for name in ["?", "l", "dn", "dt", "di", "d", "conninfo", "x", "timing", "clear"] {
            #expect(documented.contains(name), "\\\(name) is not in the help")
        }
    }
}
