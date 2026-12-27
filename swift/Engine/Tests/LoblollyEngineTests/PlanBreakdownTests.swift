import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Plan breakdown")
struct PlanBreakdownTests {

    static let allFixtures = [
        "sample-plan-spill", "sample-plan-misestimate", "sample-plan-recursive",
        "sample-plan-partitions", "sample-plan-limit", "sample-plan-estimates-only",
    ]

    @Test("Every node appears exactly once, in both orders", arguments: allFixtures)
    func coversEveryNode(name: String) throws {
        let document = try Fixtures.document(name)
        let expected = Set(document.allNodes.map(\.id))

        for order in PlanBreakdown.Order.allCases {
            let rows = PlanBreakdown.rows(for: document, order: order)
            #expect(rows.count == document.allNodes.count)
            #expect(Set(rows.map(\.nodeID)) == expected)
            // A duplicated id would give two SwiftUI rows the same identity.
            #expect(Set(rows.map(\.nodeID)).count == rows.count)
        }
    }

    /// The invariant that caught the parallel-plan share bug earlier: shares
    /// are of total work, so they must total 100% no matter the plan shape.
    @Test("Shares are normalised and total 100%", arguments: allFixtures)
    func sharesAreNormalised(name: String) throws {
        let document = try Fixtures.document(name)
        let rows = PlanBreakdown.rows(for: document, order: .planOrder)

        for row in rows {
            #expect(row.share >= 0 && row.share <= 1)
        }
        let total = rows.map(\.share).reduce(0, +)
        #expect(abs(total - 1) < 0.01, "\(name) shares totalled \(total)")
    }

    @Test("Plan order is the tree's own order, with matching depth", arguments: allFixtures)
    func planOrderMatchesTree(name: String) throws {
        let document = try Fixtures.document(name)
        let rows = PlanBreakdown.rows(for: document, order: .planOrder)

        // `allNodes` is a depth-first pre-order walk, which is how the plan
        // prints; the indentation is only meaningful if the rows agree.
        #expect(rows.map(\.nodeID) == document.allNodes.map(\.id))
        for (row, node) in zip(rows, document.allNodes) {
            #expect(row.depth == node.depth)
            #expect(row.title == node.title)
            #expect(row.subject == node.subject)
            #expect(row.kind == node.kind)
        }
        // The root is the only row at depth 0.
        #expect(rows.filter { $0.depth == 0 }.count == 1)
    }

    @Test("Slowest first is sorted descending", arguments: allFixtures)
    func slowestFirstIsSorted(name: String) throws {
        let document = try Fixtures.document(name)
        let rows = PlanBreakdown.rows(for: document, order: .slowestFirst)

        let shares = rows.map(\.share)
        #expect(shares == shares.sorted(by: >))
        // Ties break on node id, so repeated renders cannot reshuffle rows.
        for (a, b) in zip(rows, rows.dropFirst()) where a.share == b.share {
            #expect(a.nodeID < b.nodeID)
        }
    }

    @Test("Bar widths scale to the heaviest node, not to 100%")
    func barsNormaliseToMax() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let rows = PlanBreakdown.rows(for: document, order: .slowestFirst)
        let maxShare = PlanBreakdown.maxShare(rows)

        // The heaviest node is well under 100%, which is exactly why bars are
        // scaled against it -- true-scale bars would all be stubs.
        #expect(maxShare < 0.6)
        #expect(maxShare > 0)

        let top = try #require(rows.first)
        #expect(PlanBreakdown.barFraction(top, maxShare: maxShare) == 1.0)
        for row in rows {
            let fraction = PlanBreakdown.barFraction(row, maxShare: maxShare)
            #expect(fraction >= 0 && fraction <= 1)
        }
    }

    @Test("An empty or zero-share plan does not divide by zero")
    func handlesZeroMax() {
        #expect(PlanBreakdown.maxShare([]) == 0)
        let row = BreakdownRow(
            nodeID: 0, depth: 0, title: "Result", subject: nil,
            kind: .result, share: 0, selfTime: nil)
        #expect(PlanBreakdown.barFraction(row, maxShare: 0) == 0)
    }

    // MARK: Estimates-only plans

    @Test("Without ANALYZE, shares come from cost and times are absent")
    func estimatesOnlyFallsBackToCost() throws {
        let document = try Fixtures.document("sample-plan-estimates-only")
        #expect(!document.hasActuals)

        let rows = PlanBreakdown.rows(for: document, order: .slowestFirst)
        #expect(rows.count == document.allNodes.count)

        // No measurements, so no self times to show...
        #expect(rows.allSatisfy { $0.selfTime == nil })
        // ...but the bars must still be meaningful, from estimated cost.
        #expect(rows.contains { $0.share > 0 })
        let total = rows.map(\.share).reduce(0, +)
        #expect(abs(total - 1) < 0.01)
    }

    @Test("The short subject drops the schema and nothing else")
    func shortSubjects() throws {
        let rows = PlanBreakdown.rows(
            for: try Fixtures.document("sample-plan-limit"), order: .planOrder)
        let scan = try #require(rows.first { $0.subject == "shop.order_items" })
        #expect(scan.shortSubject == "order_items")
        for row in rows where row.subject == nil {
            #expect(row.shortSubject == nil)
        }
        let index = BreakdownRow(
            nodeID: 0, depth: 0, title: "Index Scan", subject: "orders_pkey",
            kind: .indexScan, share: 0, selfTime: nil)
        #expect(index.shortSubject == "orders_pkey")
    }

    @Test("Trivial rows are flagged, not dropped")
    func trivialRowsAreKept() throws {
        // Half of this fixture's nodes fall under 1%, which is why they are
        // dimmed rather than removed -- dropping them would break the tree.
        let document = try Fixtures.document("sample-plan-recursive")
        let rows = PlanBreakdown.rows(for: document, order: .planOrder)

        #expect(rows.count == document.allNodes.count)
        #expect(rows.contains { $0.isTrivial })
        #expect(rows.contains { !$0.isTrivial })
        for row in rows {
            #expect(row.isTrivial == (row.share < 0.01))
        }
    }
}
