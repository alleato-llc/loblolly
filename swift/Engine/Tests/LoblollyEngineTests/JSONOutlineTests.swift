import Foundation
import Testing
@testable import LoblollyEngine

@Suite("JSON outline")
struct JSONOutlineTests {

    static func planOutline() throws -> JSONOutlineNode {
        let text = try String(
            contentsOf: Fixtures.plansDirectory
                .appendingPathComponent("sample-plan-limit.json"),
            encoding: .utf8)
        return try #require(JSONOutline.build(json: text))
    }

    @Test("A real plan becomes a tree with the plan under the root")
    func buildsFromAPlan() throws {
        let root = try Self.planOutline()

        // EXPLAIN returns a one-element array of objects.
        #expect(root.kind == .array)
        #expect(root.children.count == 1)
        let document = try #require(root.children.first)
        #expect(document.kind == .object)
        #expect(document.children.contains { $0.key == "Plan" })
    }

    @Test("Leaves carry their value, containers carry a count")
    func summaries() throws {
        let root = try Self.planOutline()
        let document = try #require(root.children.first)
        let plan = try #require(document.children.first { $0.key == "Plan" })

        #expect(plan.summary == "{\(plan.children.count)}")
        #expect(root.summary == "[1]")

        let nodeType = try #require(plan.children.first { $0.key == "Node Type" })
        #expect(nodeType.kind == .string)
        #expect(nodeType.value == "Limit")
        #expect(nodeType.summary == nil)
    }

    /// Whole numbers must not gain a `.0`: the outline claims to show what the
    /// server sent, so `"Actual Loops": 3` has to read as `3`.
    @Test("Whole numbers keep their integer spelling")
    func numberFormatting() {
        let root = JSONOutline.build(.object([
            "loops": .number(3),
            "time": .number(1.25),
        ]))
        #expect(root.children.first { $0.key == "loops" }?.value == "3")
        #expect(root.children.first { $0.key == "time" }?.value == "1.25")
    }

    @Test("Identifiers are unique, stable, and path-shaped")
    func identifiers() throws {
        let root = try Self.planOutline()
        let all = JSONOutline.rows(of: root, expanded: JSONOutline.containerIDs(of: root))

        #expect(Set(all.map(\.id)).count == all.count, "two rows share an id")
        #expect(all.count > 20)

        // Rebuilding the same document must produce the same ids, or expanding
        // a node would collapse it again on the next redraw.
        let again = try Self.planOutline()
        #expect(JSONOutline.rows(of: again, expanded: JSONOutline.containerIDs(of: again))
                .map(\.id) == all.map(\.id))
    }

    @Test("Only the children of expanded containers are drawn")
    func expansionControlsRows() throws {
        let root = try Self.planOutline()

        #expect(JSONOutline.rows(of: root, expanded: []).count == 1)

        let justRoot = JSONOutline.rows(of: root, expanded: [root.id])
        #expect(justRoot.count == 1 + root.children.count)

        let everything = JSONOutline.rows(of: root, expanded: JSONOutline.containerIDs(of: root))
        #expect(everything.count > justRoot.count)

        // Expanding a leaf's id does nothing, rather than crashing or
        // duplicating a row.
        let leafID = try #require(everything.first { !$0.isContainer }?.id)
        #expect(JSONOutline.rows(of: root, expanded: [leafID]).count == 1)
    }

    @Test("Depth-limited expansion opens the top of the tree only")
    func depthLimitedExpansion() throws {
        let root = try Self.planOutline()

        let shallow = JSONOutline.containerIDs(of: root, throughDepth: 1)
        let all = JSONOutline.containerIDs(of: root)
        #expect(shallow.isSubset(of: all))
        #expect(shallow.count < all.count)
        #expect(shallow.contains(root.id))
    }

    /// Copying a branch has to yield JSON, not a rendering of one.
    @Test("A subtree copies out as parseable JSON")
    func subtreeText() throws {
        let root = try Self.planOutline()
        let document = try #require(root.children.first)
        let plan = try #require(document.children.first { $0.key == "Plan" })

        // The branch carries its own key, which is not valid JSON on its own;
        // the root does not, so that one must parse.
        #expect(JSONOutline.text(of: plan).hasPrefix("\"Plan\": {"))

        let whole = JSONOutline.text(of: root)
        let data = try #require(whole.data(using: .utf8))
        let reparsed = try JSONDecoder().decode(JSONValue.self, from: data)
        let rebuilt = JSONOutline.build(reparsed)
        #expect(JSONOutline.rows(of: rebuilt, expanded: JSONOutline.containerIDs(of: rebuilt))
                .count
                == JSONOutline.rows(of: root, expanded: JSONOutline.containerIDs(of: root))
                .count)
    }

    @Test("Empty containers and nulls survive the round trip")
    func edgeShapes() throws {
        let root = JSONOutline.build(.object([
            "empty": .object([:]),
            "none": .array([]),
            "missing": .null,
        ]))
        #expect(root.children.first { $0.key == "empty" }?.summary == "{0}")
        #expect(root.children.first { $0.key == "none" }?.summary == "[0]")
        #expect(root.children.first { $0.key == "missing" }?.kind == .null)

        let text = JSONOutline.text(of: root)
        let data = try #require(text.data(using: .utf8))
        #expect(throws: Never.self) {
            try JSONDecoder().decode(JSONValue.self, from: data)
        }
    }

    @Test("Text that is not JSON produces no outline")
    func rejectsNonJSON() {
        #expect(JSONOutline.build(json: "ERROR: syntax error") == nil)
        #expect(JSONOutline.build(json: "") == nil)
    }
}
