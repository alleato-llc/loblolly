import Foundation
import Testing
@testable import LoblollyEngine

/// Figures that are only right once the whole tree is considered, against
/// plans captured from the container.
@Suite("Plan attribution")
struct PlanAttributionTests {

    private func time(_ node: PlanNode) -> Double { node.metrics.exclusiveTime ?? 0 }

    /// On a serial plan each millisecond belongs to one node, so the exclusive
    /// times add up to the root's own. They used to come to nearly double here.
    @Test("Exclusive times of a serial plan add up to its total", arguments: [
        "rule-cte", "rule-scalar-initplan", "rule-looped-seqscan", "rule-partition-discard",
    ])
    func timesAddUp(name: String) throws {
        let document = try Fixtures.document(name)
        let total = try #require(document.root.metrics.inclusiveTime)
        #expect(abs(document.totalWork - total) / total < 0.02,
                "\(document.totalWork) against \(total)")
    }

    @Test("A CTE's time belongs to the CTE, not to the scan that reads it")
    func cteScan() throws {
        let document = try Fixtures.document("rule-cte")
        let scan = try #require(document.allNodes.first { $0.kind == .cteScan })
        let plan = try #require(document.allNodes.first { $0.definedCTEName == "recent" })
        #expect((scan.metrics.inclusiveTime ?? 0) > (plan.metrics.inclusiveTime ?? 0))
        #expect(time(scan) < (plan.metrics.inclusiveTime ?? 0) / 2)
        #expect(!DiagnosticEngine.analyze(document).contains { $0.nodeID == scan.id })
    }

    @Test("A scalar subquery's time is taken from the node that used it")
    func scalarInitPlan() throws {
        let document = try Fixtures.document("rule-scalar-initplan")
        let consumer = try #require(document.allNodes.first { $0.alias == "p" })
        #expect((consumer.metrics.inclusiveTime ?? 0) > 80)
        #expect(time(consumer) < 10)
    }

    @Test("A node that never ran is not a bad estimate")
    func neverExecuted() throws {
        let document = try Fixtures.document("rule-never-executed")
        let idle = document.allNodes.filter { !$0.metrics.wasExecuted }
        #expect(!idle.isEmpty)
        for node in idle {
            #expect(node.metrics.estimationFactor == nil)
        }
    }

    @Test("BitmapAnd counts no rows, so there is nothing to compare")
    func bitmapAnd() throws {
        let document = try Fixtures.document("rule-bitmapand")
        let and = try #require(document.allNodes.first { $0.nodeType == "BitmapAnd" })
        #expect(and.metrics.actualRows == 0)
        #expect(and.metrics.planRows > 100)
        #expect(document.estimateSeverity(for: and) == nil)
    }

    /// Hand-written: the shapes are ordinary, but the point is the arithmetic.
    @Test("A LIMIT's estimated cost scales down what is beneath it")
    func limitedCost() throws {
        let document = try ExplainParser.parse(json: """
            [{"Plan": {"Node Type": "Hash Join",
              "Startup Cost": 0, "Total Cost": 110, "Plan Rows": 10, "Plan Width": 4,
              "Plans": [
                {"Node Type": "Limit", "Startup Cost": 0, "Total Cost": 10,
                 "Plan Rows": 10, "Plan Width": 4, "Plans": [
                   {"Node Type": "Seq Scan", "Relation Name": "t", "Alias": "t",
                    "Startup Cost": 0, "Total Cost": 1000, "Plan Rows": 1000,
                    "Plan Width": 4}]}]}}]
            """)
        let scan = try #require(document.allNodes.first { $0.kind == .seqScan })
        #expect(abs(document.costShare(of: scan) - 10.0 / 110) < 0.001)
    }

    // MARK: Loops under a Gather

    @Test("Processes and re-runs are told apart, including when they combine")
    func loopsUnderGather() throws {
        let document = try Fixtures.document("rule-parallel-nestedloop")
        let outer = try #require(document.allNodes.first { $0.alias == "oi" })
        let inner = try #require(document.allNodes.first { $0.alias == "p" })

        #expect(document.loopsCountProcesses(outer))
        #expect(!document.loopsCountProcesses(inner))
        #expect(document.processesByNode[inner.id] == 3)

        let text = MetricGuide.loopsExplanation(inner, document)
        #expect(text.contains("spread over 3 parallel"))
    }

    // MARK: Numbers

    @Test("A 64-bit identifier survives intact")
    func exactIntegers() throws {
        let value = try JSONDecoder().decode(
            JSONValue.self, from: Data("-298059197095157326".utf8))
        #expect(value.stringValue == "-298059197095157326")
        #expect(String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            == "-298059197095157326")
    }

    @Test("A number past the 64-bit range is a number, not a crash")
    func hugeNumbers() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data("1e19".utf8))
        #expect(value.intValue == nil)
        #expect(value.stringValue != nil)
    }

    @Test("A copied branch is valid JSON whatever the strings hold")
    func copiedBranch() throws {
        let filter = "(\"Name\" = 'a\\b\nc')"
        let source = try JSONEncoder().encode(["Filter": filter])
        let outline = try #require(
            JSONOutline.build(json: String(decoding: source, as: UTF8.self)))
        let copied = JSONOutline.text(of: outline)
        let back = try JSONDecoder().decode([String: String].self, from: Data(copied.utf8))
        #expect(back["Filter"] == filter)
    }

    @Test("Rounding never prints a full unit of the smaller size")
    func roundingBoundaries() {
        #expect(Fmt.rows(999_999) == "1M")
        #expect(Fmt.rows(999.7) == "1k")
        #expect(Fmt.duration(999.7) == "1 s")
        #expect(Fmt.duration(119_990) == "2m 0s")
        #expect(Fmt.duration(59_990) == "1m 0s")
    }
}
