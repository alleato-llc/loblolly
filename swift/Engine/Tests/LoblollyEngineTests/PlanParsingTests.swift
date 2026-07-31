import Foundation
import Testing
@testable import LoblollyEngine

@Suite("EXPLAIN parsing")
struct PlanParsingTests {

    @Test("Parses a real plan with actuals, buffers and settings")
    func parsesSpillPlan() throws {
        let document = try Fixtures.document("sample-plan-spill")

        #expect(document.root.nodeType == "Sort")
        #expect(document.root.kind == .sort)
        #expect(document.hasActuals)
        #expect(document.allNodes.count == 5)

        let execution = try #require(document.executionTime)
        #expect(execution > 0)
        #expect(document.planningTime != nil)
        #expect(!document.settings.isEmpty)
    }

    /// A dictionary iterates in an arbitrary order that can differ between
    /// runs, so the settings list needs an order chosen for it or it shuffles.
    @Test("Settings come back in a stable alphabetical order")
    func settingsAreOrdered() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let sorted = document.sortedSettings

        #expect(sorted.count == document.settings.count)
        #expect(sorted.map(\.key) == document.settings.keys.sorted())
        for (key, value) in sorted {
            #expect(document.settings[key] == value)
        }
    }

    @Test("Recovers the disk spill that the seed data was designed to produce")
    func detectsExternalSort() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let sort = document.root

        let method = try #require(sort.metrics.sortMethod)
        #expect(method.lowercased().contains("external"))
        #expect((sort.metrics.sortSpaceUsedKB ?? 0) > 0)
        #expect(document.totalBuffers.totalTemp > 0)
    }

    @Test("Node ids are assigned in pre-order and are unique")
    func nodeIDsAreStable() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let ids = document.allNodes.map(\.id)
        #expect(ids == Array(0..<ids.count))
        #expect(Set(ids).count == ids.count)
    }

    @Test("Exclusive time never exceeds inclusive time, and sums to the root")
    func exclusiveTimeAccounting() throws {
        let document = try Fixtures.document("sample-plan-spill")

        for node in document.allNodes {
            guard let inclusive = node.metrics.inclusiveTime,
                  let exclusive = node.metrics.exclusiveTime else { continue }
            #expect(exclusive <= inclusive + 0.0001)
            #expect(exclusive >= 0)
        }

        // Every node's own work should add up to the whole tree's work. This
        // fixture is a serial plan, so that also equals the root's total time.
        let rootInclusive = try #require(document.root.metrics.inclusiveTime)
        #expect(abs(document.totalWork - rootInclusive) < rootInclusive * 0.02)
    }

    /// Regression test. Below a `Gather`, node time is per-worker and gets
    /// multiplied by the loop count, so summed work exceeds wall-clock time.
    /// Dividing shares by `executionTime` therefore produced percentages that
    /// added up to far more than 100% on any parallel plan.
    @Test("Time shares total 100% even when the plan ran in parallel")
    func timeSharesAreNormalised() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let document = try Fixtures.document(name)

            let shares = document.allNodes.map { document.timeShare(of: $0) }
            for share in shares {
                #expect(share >= 0 && share <= 1)
            }
            let total = shares.reduce(0, +)
            #expect(abs(total - 1) < 0.01, "\(name) shares summed to \(total)")
        }
    }

    @Test("Parallel plans report more work than wall-clock time")
    func parallelWorkExceedsWallTime() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        try #require(document.usedParallelWorkers)
        let execution = try #require(document.executionTime)
        // The whole point: worker time is concurrent, so it out-totals the clock.
        #expect(document.totalWork > execution)
    }

    @Test("Buffers are de-cumulated into per-node figures")
    func exclusiveBuffers() throws {
        let document = try Fixtures.document("sample-plan-spill")
        // Postgres reports buffers cumulatively, so a parent can never show
        // fewer than its children.
        for node in document.allNodes {
            let childTotal = node.children.reduce(0) { $0 + $1.metrics.buffers.sharedHit }
            #expect(node.metrics.buffers.sharedHit >= childTotal)
            #expect(node.metrics.exclusiveBuffers.sharedHit >= 0)
        }
    }

    @Test("Rejects input that is not EXPLAIN JSON")
    func rejectsGarbage() throws {
        #expect(throws: ExplainParseError.self) {
            try ExplainParser.parse(json: "not json at all")
        }
        #expect(throws: ExplainParseError.self) {
            try ExplainParser.parse(json: "{\"something\": 1}")
        }
        #expect(throws: ExplainParseError.self) {
            try ExplainParser.parse(json: "")
        }
    }

    @Test("Accepts a bare object as well as the usual single-element array")
    func acceptsBareObject() throws {
        let wrapped = try Fixtures.plan("sample-plan-spill")
        let data = try #require(wrapped.data(using: .utf8))
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [Any])
        let object = try #require(array.first)
        let rewrapped = try JSONSerialization.data(withJSONObject: object)

        let document = try ExplainParser.parse(
            json: String(decoding: rewrapped, as: UTF8.self))
        #expect(document.root.nodeType == "Sort")
    }

    @Test("Unmodelled JSON keys survive into the node's raw dictionary")
    func preservesUnknownFields() throws {
        let document = try Fixtures.document("sample-plan-spill")
        // Whatever else changes, the recursive key must not leak into raw.
        for node in document.allNodes {
            #expect(node.raw["Plans"] == nil)
        }
        #expect(document.root.raw["Sort Key"] != nil)
    }
}

@Suite("Row estimation")
struct EstimationTests {

    @Test("Finds the deliberate misestimate from the unanalyzed reviews table")
    func detectsMisestimate() throws {
        let document = try Fixtures.document("sample-plan-misestimate")

        let worst = try #require(
            document.allNodes
                .filter { max($0.metrics.actualRows ?? 0, $0.metrics.planRows) >= 100 }
                .max { ($0.metrics.estimationFactor ?? 0) < ($1.metrics.estimationFactor ?? 0) })

        let factor = try #require(worst.metrics.estimationFactor)
        #expect(factor >= 5, "seed data should produce a clear misestimate")
    }

    @Test("Estimation factor is always >= 1 and direction is consistent")
    func factorIsNormalised() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let document = try Fixtures.document(name)
            for node in document.allNodes {
                guard let factor = node.metrics.estimationFactor,
                      let actual = node.metrics.actualRows else { continue }
                #expect(factor >= 1)
                if node.metrics.estimateWasLow {
                    #expect(max(actual, 1) >= max(node.metrics.planRows, 1))
                } else {
                    #expect(max(node.metrics.planRows, 1) >= max(actual, 1))
                }
            }
        }
    }
}
