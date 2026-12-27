import Foundation
import Testing
@testable import LoblollyEngine

/// Direct tests for the value types `PlanNode` was decomposed into.
///
/// They were previously exercised only through the parser, which meant a bug in
/// `BufferUsage` arithmetic or `NodeKind` classification would surface as a
/// confusing failure somewhere downstream rather than here.
@Suite("Node kind")
struct NodeKindTests {

    @Test("Every EXPLAIN node type name maps to a kind")
    func mapsKnownNames() {
        let expected: [String: NodeKind] = [
            "Seq Scan": .seqScan,
            "Index Scan": .indexScan,
            "Index Only Scan": .indexOnlyScan,
            "Bitmap Heap Scan": .bitmapHeapScan,
            "Bitmap Index Scan": .bitmapIndexScan,
            "Nested Loop": .nestedLoop,
            "Hash Join": .hashJoin,
            "Merge Join": .mergeJoin,
            "Hash": .hash,
            "Sort": .sort,
            "Incremental Sort": .incrementalSort,
            "Aggregate": .aggregate,
            "HashAggregate": .hashAggregate,
            "GroupAggregate": .groupAggregate,
            "Gather": .gather,
            "Gather Merge": .gatherMerge,
            "Append": .append,
            "Merge Append": .mergeAppend,
            "Recursive Union": .recursiveUnion,
            "WorkTable Scan": .workTableScan,
            "CTE Scan": .cteScan,
            "Limit": .limit,
            "Materialize": .materialize,
            "Memoize": .memoize,
            "ModifyTable": .modifyTable,
        ]
        for (name, kind) in expected {
            #expect(NodeKind(nodeType: name) == kind, "\(name) misclassified")
        }
    }

    @Test("An unrecognised node type degrades to .other rather than crashing")
    func unknownFallsBack() {
        #expect(NodeKind(nodeType: "Quantum Scan") == .other)
        #expect(NodeKind(nodeType: "") == .other)
    }

    @Test("Category predicates agree with the classification")
    func categories() {
        for kind: NodeKind in [.seqScan, .indexScan, .indexOnlyScan,
                               .bitmapHeapScan, .bitmapIndexScan, .foreignScan] {
            #expect(kind.isScan, "\(kind) should be a scan")
            #expect(!kind.isJoin)
        }
        for kind: NodeKind in [.nestedLoop, .hashJoin, .mergeJoin] {
            #expect(kind.isJoin, "\(kind) should be a join")
            #expect(!kind.isScan)
        }
        // Blocking decides how far a LIMIT reaches; getting it wrong
        // resurrects the estimate-suppression bug.
        for kind: NodeKind in [.sort, .hash, .hashAggregate, .aggregate, .setOp] {
            #expect(kind.isBlocking, "\(kind) should block")
        }
        for kind: NodeKind in [.limit, .gather, .nestedLoop, .seqScan, .incrementalSort,
                               .materialize, .windowAgg, .recursiveUnion] {
            #expect(!kind.isBlocking, "\(kind) should not block")
        }
    }

    @Test("Aggregate strategy refines the kind")
    func aggregateStrategy() throws {
        for (strategy, expected) in [("Hashed", NodeKind.hashAggregate),
                                     ("Sorted", .groupAggregate),
                                     ("Plain", .aggregate)] {
            let json = """
                [{"Plan": {"Node Type": "Aggregate", "Strategy": "\(strategy)",
                  "Startup Cost": 0, "Total Cost": 1, "Plan Rows": 1, "Plan Width": 4}}]
                """
            let document = try ExplainParser.parse(json: json)
            #expect(document.root.kind == expected, "strategy \(strategy)")
        }
    }
}

@Suite("Buffer usage")
struct BufferUsageTests {

    @Test("Subtraction is per-field and never goes negative")
    func subtraction() {
        let parent = BufferUsage(sharedHit: 100, sharedRead: 50, tempRead: 10, tempWritten: 5)
        let child = BufferUsage(sharedHit: 40, sharedRead: 60, tempRead: 2, tempWritten: 1)
        let exclusive = parent - child

        #expect(exclusive.sharedHit == 60)
        // Children can report more than the parent on odd plans; clamping
        // keeps a nonsense negative out of the UI.
        #expect(exclusive.sharedRead == 0)
        #expect(exclusive.tempRead == 8)
        #expect(exclusive.tempWritten == 4)
    }

    @Test("Addition sums every field")
    func addition() {
        let a = BufferUsage(sharedHit: 1, sharedRead: 2, localHit: 3, tempWritten: 4)
        let b = BufferUsage(sharedHit: 10, sharedRead: 20, localHit: 30, tempWritten: 40)
        let total = a + b
        #expect(total.sharedHit == 11)
        #expect(total.sharedRead == 22)
        #expect(total.localHit == 33)
        #expect(total.tempWritten == 44)
    }

    @Test("Derived figures")
    func derived() {
        #expect(BufferUsage().isEmpty)
        #expect(!BufferUsage(sharedHit: 1).isEmpty)

        let usage = BufferUsage(sharedHit: 75, sharedRead: 25, tempRead: 3, tempWritten: 7)
        #expect(usage.totalRead == 25)
        #expect(usage.totalTemp == 10)
        #expect(usage.cacheHitRatio == 0.75)

        // No pages touched means the ratio is unknown, not 0% or 100%.
        #expect(BufferUsage().cacheHitRatio == nil)
    }
}

@Suite("Node metrics")
struct NodeMetricsTests {

    private func parse(_ body: String) throws -> PlanNode {
        try ExplainParser.parse(json: "[{\"Plan\": {\(body)}}]").root
    }

    @Test("Inclusive time multiplies by loops; exclusive subtracts children")
    func timeDerivation() throws {
        let node = try parse("""
            "Node Type": "Nested Loop",
            "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1, "Plan Width": 4,
            "Actual Startup Time": 0, "Actual Total Time": 10, "Actual Rows": 1,
            "Actual Loops": 3,
            "Plans": [{
              "Node Type": "Seq Scan", "Relation Name": "t", "Parent Relationship": "Outer",
              "Startup Cost": 0, "Total Cost": 40, "Plan Rows": 1, "Plan Width": 4,
              "Actual Startup Time": 0, "Actual Total Time": 4, "Actual Rows": 1,
              "Actual Loops": 3}]
            """)
        // 10ms x 3 loops
        #expect(node.metrics.inclusiveTime == 30)
        // minus the child's 4 x 3
        #expect(node.metrics.exclusiveTime == 18)
        #expect(node.children[0].metrics.exclusiveTime == 12)
        // Cost is de-cumulated the same way.
        #expect(node.metrics.exclusiveCost == 60)
    }

    @Test("Estimation factor is direction-aware and normalised")
    func estimation() throws {
        let under = try parse("""
            "Node Type": "Seq Scan", "Startup Cost": 0, "Total Cost": 1,
            "Plan Rows": 100, "Plan Width": 4,
            "Actual Startup Time": 0, "Actual Total Time": 1,
            "Actual Rows": 5000, "Actual Loops": 1
            """)
        #expect(under.metrics.estimateWasLow)
        #expect(under.metrics.estimationFactor == 50)

        let over = try parse("""
            "Node Type": "Seq Scan", "Startup Cost": 0, "Total Cost": 1,
            "Plan Rows": 5000, "Plan Width": 4,
            "Actual Startup Time": 0, "Actual Total Time": 1,
            "Actual Rows": 100, "Actual Loops": 1
            """)
        #expect(!over.metrics.estimateWasLow)
        #expect(over.metrics.estimationFactor == 50)
    }

    @Test("Without ANALYZE there are no actuals to derive from")
    func noActuals() throws {
        let node = try parse("""
            "Node Type": "Seq Scan", "Startup Cost": 0, "Total Cost": 10,
            "Plan Rows": 100, "Plan Width": 4
            """)
        #expect(node.metrics.actualRows == nil)
        #expect(node.metrics.inclusiveTime == nil)
        #expect(node.metrics.exclusiveTime == nil)
        #expect(node.metrics.estimationFactor == nil)
        #expect(!node.metrics.hasTiming)
        // Cost still derives.
        #expect(node.metrics.totalCost == 10)
    }
}

@Suite("JSON value")
struct JSONValueTests {

    private func decode(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test("Decodes every JSON shape")
    func shapes() throws {
        #expect(try decode("null") == .null)
        #expect(try decode("true") == .bool(true))
        #expect(try decode("42") == .number(42))
        #expect(try decode("\"hi\"") == .string("hi"))
        #expect(try decode("[1,2]") == .array([.number(1), .number(2)]))
        #expect(try decode("{\"a\":1}") == .object(["a": .number(1)]))
    }

    /// Postgres reports some numeric fields as strings depending on release,
    /// so the accessors coerce rather than returning nil.
    @Test("Accessors coerce across representations")
    func coercion() throws {
        #expect(try decode("\"12.5\"").doubleValue == 12.5)
        #expect(try decode("12.5").intValue == 13)
        #expect(try decode("7").stringValue == "7")
        #expect(try decode("\"on\"").boolValue == true)
        #expect(try decode("\"off\"").boolValue == false)
        #expect(try decode("1").boolValue == true)

        // Genuine mismatches stay nil rather than guessing.
        #expect(try decode("\"nonsense\"").doubleValue == nil)
        #expect(try decode("null").stringValue == nil)
        #expect(try decode("[1]").objectValue == nil)
    }

    @Test("Display flattens nested values to one line")
    func display() throws {
        #expect(try decode("[\"a\",\"b\"]").displayString == "a, b")
        #expect(try decode("{\"b\":2,\"a\":1}").displayString == "a: 1, b: 2")
        #expect(try decode("null").displayString == "null")
    }

    @Test("Non-finite doubles do not produce a bogus int")
    func nonFinite() {
        #expect(JSONValue.number(.infinity).intValue == nil)
        #expect(JSONValue.number(.nan).intValue == nil)
    }
}

@Suite("Formatting edge cases")
struct FormattingEdgeTests {

    @Test("Very large and very small values stay readable")
    func extremes() {
        #expect(Fmt.rows(2_500_000_000) == "2.5B")
        #expect(Fmt.rows(0.25) == "0.25")
        #expect(Fmt.duration(0.0001) == "0 ms")
        #expect(Fmt.duration(3_600_000).contains("m "))
    }

    @Test("Byte and block sizes pick a unit")
    func sizes() {
        #expect(Fmt.blocks(0) == "0 B")
        // Blocks are 8kB apiece.
        #expect(Fmt.blocks(128) == "1 MB")
        #expect(Fmt.kilobytes(2048) == "2 MB")
    }

    @Test("Share precision adapts to magnitude")
    func share() {
        // Small shares keep a decimal; three nodes all showing "0%" says nothing.
        #expect(Fmt.share(0.004) == "0.4%")
        #expect(Fmt.share(0.34) == "34%")
    }

    @Test("Percent and factor")
    func percentAndFactor() {
        #expect(Fmt.percent(0.5) == "50%")
        #expect(Fmt.percent(0.125, decimals: 1) == "12.5%")
        #expect(Fmt.factor(1) == "1x")
        #expect(Fmt.factor(999.6) == "1000x")
    }
}
