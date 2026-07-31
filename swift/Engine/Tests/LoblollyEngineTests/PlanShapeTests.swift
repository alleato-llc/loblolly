import Foundation
import Testing
@testable import LoblollyEngine

/// Runs the whole pipeline over every captured plan.
///
/// The fixtures cover structurally different shapes on purpose: a serial sort,
/// a parallel multi-join, a recursive CTE (`Recursive Union` / `WorkTable Scan`
/// / `CTE Scan`) and an `Append` over 15 table partitions. Those exercise
/// different branches of the parser, the layout and the rules, and a plan shape
/// that crashes the app is a far worse failure than one that is analysed
/// imperfectly.
@Suite("Plan shapes")
struct PlanShapeTests {

    static let allFixtures = [
        "sample-plan-spill",
        "sample-plan-misestimate",
        "sample-plan-recursive",
        "sample-plan-partitions",
        "sample-plan-limit",
    ]

    @Test("Parses, analyses, summarises and lays out", arguments: allFixtures)
    func endToEnd(name: String) throws {
        let document = try Fixtures.document(name)

        #expect(!document.allNodes.isEmpty)
        #expect(document.hasActuals)

        let findings = DiagnosticEngine.analyze(document)
        let ids = Set(document.allNodes.map(\.id))
        for finding in findings {
            if let nodeID = finding.nodeID { #expect(ids.contains(nodeID)) }
            #expect(!finding.title.isEmpty)
            #expect(!finding.detail.isEmpty)
        }

        let summary = PlanSummary.build(document: document, findings: findings)
        #expect(!summary.paragraphs.isEmpty)
        for text in summary.paragraphs + [summary.headline, summary.verdict] {
            #expect(!text.isEmpty)
            // An unset optional reaching user-facing prose is a bug, not a typo.
            #expect(!text.contains("Optional("))
            #expect(!text.contains("nil"))
            #expect(!text.contains("—x"))
        }

        let layout = PlanLayoutEngine.layout(document)
        #expect(layout.nodes.count == document.allNodes.count)
        #expect(layout.edges.count == document.allNodes.count - 1)
        for node in layout.nodes {
            #expect(node.frame.maxX <= layout.contentSize.width)
            #expect(node.frame.maxY <= layout.contentSize.height)
        }
    }

    @Test("Time shares stay normalised on every shape", arguments: allFixtures)
    func sharesAreNormalised(name: String) throws {
        let document = try Fixtures.document(name)
        let total = document.allNodes.map { document.timeShare(of: $0) }.reduce(0, +)
        #expect(abs(total - 1) < 0.01, "\(name) summed to \(total)")
    }

    @Test("Nodes at the same depth never overlap", arguments: allFixtures)
    func noOverlapsAtAnyDepth(name: String) throws {
        let layout = PlanLayoutEngine.layout(try Fixtures.document(name))
        let byDepth = Dictionary(grouping: layout.nodes, by: \.depth)
        for (depth, siblings) in byDepth {
            let sorted = siblings.sorted { $0.frame.minX < $1.frame.minX }
            for (left, right) in zip(sorted, sorted.dropFirst()) {
                #expect(left.frame.maxX <= right.frame.minX,
                        "\(name) depth \(depth): \(left.id) overlaps \(right.id)")
            }
        }
    }

    @Test("A wide Append fans out rather than stacking")
    func partitionedAppendFansOut() throws {
        let document = try Fixtures.document("sample-plan-partitions")
        let layout = PlanLayoutEngine.layout(document)

        let append = try #require(document.allNodes.first { $0.kind == .append })
        #expect(append.children.count > 5, "fixture should scan many partitions")

        // Every partition scan gets its own horizontal slot, so the canvas has
        // to be wide. This is what would break if the layout collapsed them.
        let xs = append.children.compactMap { layout.frame(of: $0.id)?.midX }
        #expect(Set(xs).count == append.children.count)
        #expect(layout.contentSize.width > 1_000)
    }

    @Test("Recursive CTE nodes are classified, not dumped into `other`")
    func recursiveNodesAreClassified() throws {
        let document = try Fixtures.document("sample-plan-recursive")
        let kinds = Set(document.allNodes.map(\.kind))
        #expect(kinds.contains(.recursiveUnion))
        #expect(kinds.contains(.workTableScan))
        #expect(kinds.contains(.cteScan))
        #expect(!kinds.contains(.other), "an unclassified node type slipped through")
    }
}
