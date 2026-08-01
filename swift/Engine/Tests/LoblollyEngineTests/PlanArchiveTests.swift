import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Plan archive")
struct PlanArchiveTests {

    static let query = "SELECT c.customer_id FROM shop.customers c LIMIT 50;"

    /// The whole point of saving the query with the plan: a saved file has to
    /// come back linked to the statement it came from, not to whatever happens
    /// to be in the editor when it is reopened.
    @Test("A saved plan reopens with its own query, not the caller's")
    func roundTripsTheQuery() throws {
        let original = try String(
            contentsOf: Fixtures.plansDirectory
                .appendingPathComponent("sample-plan-limit.json"),
            encoding: .utf8)

        let archived = try PlanArchive.archive(planJSON: original, query: Self.query)
        #expect(PlanArchive.queryText(in: archived) == Self.query)

        let reopened = try ExplainParser.parse(json: archived)
        #expect(reopened.queryText == Self.query)

        // And the plan itself survives the trip unchanged.
        let before = try ExplainParser.parse(json: original)
        #expect(reopened.allNodes.count == before.allNodes.count)
        #expect(reopened.root.nodeType == before.root.nodeType)
        #expect(reopened.executionTime == before.executionTime)
        #expect(reopened.settings == before.settings)
    }

    /// An explicit query still wins -- pasting a plan while editing a statement
    /// should link against what is on screen.
    @Test("An explicit query overrides the embedded one")
    func explicitQueryWins() throws {
        let plan = #"{"Plan": {"Node Type": "Result"}, "Query Text": "SELECT 1;"}"#
        let parsed = try ExplainParser.parse(json: plan, query: "SELECT 2;")
        #expect(parsed.queryText == "SELECT 2;")
    }

    /// `auto_explain` writes `Query Text` itself. If a plan already carries a
    /// statement, that one is the truth about how it ran.
    @Test("An existing Query Text is never overwritten")
    func doesNotOverwrite() throws {
        let plan = #"[{"Plan": {"Node Type": "Result"}, "Query Text": "SELECT 1;"}]"#
        let archived = try PlanArchive.archive(planJSON: plan, query: "SELECT 999;")
        #expect(PlanArchive.queryText(in: archived) == "SELECT 1;")
    }

    /// EXPLAIN normally returns a one-element array and some tools hand back a
    /// bare object. Both are accepted, so both have to survive.
    @Test("Both accepted top-level shapes survive", arguments: [
        #"[{"Plan": {"Node Type": "Result"}}]"#,
        #"{"Plan": {"Node Type": "Result"}}"#,
    ])
    func preservesShape(plan: String) throws {
        let archived = try PlanArchive.archive(planJSON: plan, query: Self.query)
        #expect(archived.hasPrefix(plan.hasPrefix("[") ? "[" : "{"))
        #expect(try ExplainParser.parse(json: archived).queryText == Self.query)
    }

    @Test("Nonsense in is an error out, not a silent empty file")
    func rejectsNonJSON() {
        #expect(throws: (any Error).self) {
            try PlanArchive.archive(planJSON: "not a plan", query: Self.query)
        }
        #expect(PlanArchive.queryText(in: "not a plan") == nil)
    }

    @Test("A plan with no embedded query reports none")
    func noQueryText() throws {
        let plan = #"[{"Plan": {"Node Type": "Result"}}]"#
        #expect(PlanArchive.queryText(in: plan) == nil)
        #expect(try ExplainParser.parse(json: plan).queryText == nil)
    }

    @Test("Pretty-printing keeps the plan parseable and gains line breaks")
    func prettyPrints() throws {
        let original = try String(
            contentsOf: Fixtures.plansDirectory
                .appendingPathComponent("sample-plan-limit.json"),
            encoding: .utf8)

        let pretty = PlanArchive.prettyPrinted(original)
        #expect(pretty.contains("\n"))
        #expect(try ExplainParser.parse(json: pretty).allNodes.count
                == ExplainParser.parse(json: original).allNodes.count)
    }

    /// The one case where a person most needs the server's exact words is when
    /// the server said something that will not parse.
    @Test("Unparseable input is returned verbatim rather than swallowed")
    func prettyPrintingIsLossless() {
        #expect(PlanArchive.prettyPrinted("ERROR: syntax error") == "ERROR: syntax error")
        #expect(PlanArchive.prettyPrinted("") == "")
    }

    /// The filename is what the plan is findable by later, so it should name
    /// the relation the time went into rather than the root node type.
    @Test("Filenames are named after where the time went")
    func filename() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let name = PlanArchive.suggestedFilename(for: document)

        #expect(name.hasSuffix("-plan.json"))
        #expect(name == name.lowercased())

        // `shop.orders` has to become `shop-orders`: a dot in the stem reads as
        // an extension, and a slash would make the name a path.
        let stem = name.replacingOccurrences(of: ".json", with: "")
        #expect(!stem.contains("."), "dots in the stem look like an extension")
        #expect(!stem.contains("/"), "a slash would be a path, not a name")

        let heaviest = try #require(
            document.nodesByExclusiveTime.lazy.compactMap(\.subject).first)
        #expect(name.contains(heaviest.replacingOccurrences(of: ".", with: "-").lowercased()))
    }
}
