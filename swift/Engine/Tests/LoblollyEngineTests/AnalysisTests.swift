import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Diagnostics")
struct DiagnosticTests {

    @Test("Flags the disk-spilling sort")
    func reportsDiskSort() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let findings = DiagnosticEngine.analyze(document)

        let spill = try #require(findings.first { $0.rule == .diskSort })
        #expect(spill.severity >= .moderate)
        #expect(spill.nodeID == document.root.id)
        #expect(spill.recommendation?.contains("work_mem") == true)
    }

    @Test("Flags the row misestimate")
    func reportsMisestimate() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let findings = DiagnosticEngine.analyze(document)
        #expect(findings.contains { $0.rule == .rowMisestimate })
    }

    @Test("Findings are sorted worst-first")
    func findingsAreRanked() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let findings = DiagnosticEngine.analyze(try Fixtures.document(name))
            let severities = findings.map(\.severity)
            #expect(severities == severities.sorted(by: >))
            for (above, below) in zip(findings, findings.dropFirst())
            where above.severity == below.severity {
                #expect(above.share >= below.share, "ties go to the larger share")
            }
        }
    }

    @Test("Finding ids are unique, so SwiftUI lists stay stable")
    func findingIDsAreUnique() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let findings = DiagnosticEngine.analyze(try Fixtures.document(name))
            #expect(Set(findings.map(\.id)).count == findings.count)
        }
    }

    @Test("Every node a finding points at actually exists")
    func findingsReferenceRealNodes() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let document = try Fixtures.document(name)
            let ids = Set(document.allNodes.map(\.id))
            for finding in DiagnosticEngine.analyze(document) {
                if let nodeID = finding.nodeID { #expect(ids.contains(nodeID)) }
            }
        }
    }

    /// Regression test. The `Sort` under `LIMIT 20` estimates 3,600 rows and
    /// produces 20 — a 180x "overestimate" that is purely the limit stopping it
    /// early. Reporting that crowded out the plan's real problems and made the
    /// summary claim row estimates were unreliable when they were fine.
    @Test("A LIMIT cutting a node short is not reported as a bad estimate")
    func limitTruncationIsNotAMisestimate() throws {
        let document = try Fixtures.document("sample-plan-limit")

        let sort = try #require(document.allNodes.first { $0.kind == .sort })
        // The raw numbers really are far apart...
        #expect((sort.metrics.estimationFactor ?? 0) >= 100)
        #expect(!sort.metrics.estimateWasLow)
        #expect(document.truncatedByLimit.contains(sort.id))

        // ...but no estimation finding should be raised for it.
        let findings = DiagnosticEngine.analyze(document)
        #expect(!findings.contains { $0.rule == .rowMisestimate && $0.nodeID == sort.id })

        // And the summary must not lead with it.
        let summary = PlanSummary.build(document: document, findings: findings)
        let prose = summary.paragraphs.joined(separator: " ")
        #expect(!prose.contains("180x"))
        #expect(summary.stats.first { $0.label == "Worst estimate" }?.caption != "Sort")
    }

    /// Findings must name a node the way the canvas and inspector do.
    ///
    /// This plan has both a `Hash Join` and a `Parallel Hash Join`. A finding
    /// titled "Hash Join is 33% of the plan's work" sent the reader to the
    /// wrong card, because the rules used `nodeType` while the UI used `title`.
    @Test("Finding titles use the same node label as the canvas")
    func findingTitlesMatchCardLabels() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let findings = DiagnosticEngine.analyze(document)

        let hotspot = try #require(findings.first { $0.rule == .hotspot })
        let node = try #require(hotspot.nodeID.flatMap { document.root.node(withID: $0) })
        #expect(hotspot.title.hasPrefix(node.title),
                "finding says \"\(hotspot.title)\" but the card says \"\(node.title)\"")

        // The distinction has to be real for this test to mean anything.
        #expect(node.title == "Parallel Hash Join")
        #expect(document.allNodes.contains { $0.title == "Hash Join" })
    }

    /// A `LIMIT` reaches only as far as the first blocking node.
    ///
    /// In this plan the chain is Limit → Sort → Aggregate → Gather → Hash Join
    /// → Parallel Hash Join. The `Sort` has to read every input row before it
    /// can emit the smallest, so nothing below it stops early and its estimates
    /// are perfectly fair to judge. Suppressing them hid real errors — the
    /// Parallel Hash Join's 295k-vs-235k was being reported as "capped by
    /// LIMIT" when the limit had nothing to do with it.
    @Test("LIMIT truncation stops at the first blocking node")
    func truncationStopsAtBlockingNodes() throws {
        let document = try Fixtures.document("sample-plan-limit")

        let sort = try #require(document.allNodes.first { $0.kind == .sort })
        let limit = try #require(document.allNodes.first { $0.kind == .limit })

        // The Sort's own output is capped by the limit.
        #expect(document.truncatedByLimit.contains(sort.id))
        // The Limit itself produces exactly what it promised.
        #expect(!document.truncatedByLimit.contains(limit.id))

        // Everything below the Sort ran to completion.
        for node in sort.flattened where node.id != sort.id {
            #expect(!document.truncatedByLimit.contains(node.id),
                    "\(node.title) is below a blocking Sort and was not truncated")
        }

        // Concretely: the hash join's estimate must be judged normally again.
        let hashJoin = try #require(
            document.allNodes.first { $0.kind == .hashJoin && $0.parallelAware })
        #expect(document.estimateErrorIsGenuine(hashJoin))
    }

    /// The node card's estimate badge and the findings list both key off
    /// `estimateErrorIsGenuine`. If they ever diverge the canvas shows a red
    /// multiplier for something the analysis has deliberately ignored, which
    /// is worse than showing nothing.
    @Test("The canvas badge agrees with the findings", arguments: [
        "sample-plan-limit", "sample-plan-misestimate", "sample-plan-spill",
    ])
    func badgeMatchesFindings(name: String) throws {
        let document = try Fixtures.document(name)
        let findings = DiagnosticEngine.analyze(document)
        let flagged = Set(findings.filter { $0.rule == .rowMisestimate }.compactMap(\.nodeID))

        for node in document.allNodes {
            let wouldBadge = document.estimateErrorIsGenuine(node)
                && (node.metrics.estimationFactor ?? 0) >= 10
            // A badge without a finding is the contradiction we care about.
            // (A finding without a badge cannot happen: the rule is stricter.)
            if wouldBadge, !flagged.contains(node.id) {
                let rows = max(node.metrics.actualRows ?? 0, node.metrics.planRows)
                #expect(rows < 100,
                        "\(node.title) would show a badge but raised no finding")
            }
        }
    }

    @Test("Under-estimates below a LIMIT are still reported")
    func limitDoesNotMaskUnderestimates() throws {
        // A limit can only make a node produce *fewer* rows than expected, so
        // an under-estimate underneath one is still a genuine planner error.
        let json = """
            [{"Plan": {
              "Node Type": "Limit", "Startup Cost": 0, "Total Cost": 10,
              "Plan Rows": 20, "Plan Width": 4,
              "Actual Startup Time": 0, "Actual Total Time": 5,
              "Actual Rows": 20, "Actual Loops": 1,
              "Plans": [
                {"Node Type": "Seq Scan", "Relation Name": "orders", "Alias": "o",
                 "Startup Cost": 0, "Total Cost": 9, "Plan Rows": 100, "Plan Width": 4,
                 "Actual Startup Time": 0, "Actual Total Time": 5,
                 "Actual Rows": 50000, "Actual Loops": 1}
              ]}}]
            """
        let document = try ExplainParser.parse(json: json)
        let scan = try #require(document.allNodes.first { $0.kind == .seqScan })
        #expect(document.truncatedByLimit.contains(scan.id))
        #expect(scan.metrics.estimateWasLow)

        let findings = DiagnosticEngine.analyze(document)
        #expect(findings.contains { $0.rule == .rowMisestimate && $0.nodeID == scan.id })
    }

    @Test("A plan without ANALYZE says so and stays quiet otherwise")
    func handlesEstimateOnlyPlan() throws {
        // Strip every actual measurement, leaving a costs-only plan.
        let json = """
            [{"Plan": {"Node Type": "Seq Scan", "Relation Name": "orders",
                       "Startup Cost": 0.0, "Total Cost": 7578.0,
                       "Plan Rows": 300000, "Plan Width": 24}}]
            """
        let document = try ExplainParser.parse(json: json)
        #expect(!document.hasActuals)

        let findings = DiagnosticEngine.analyze(document)
        #expect(findings.contains { $0.rule == .noAnalyze })
        // Nothing that depends on measurements should fire.
        #expect(!findings.contains { $0.rule == .hotspot })
        #expect(!findings.contains { $0.rule == .rowMisestimate })
    }
}

@Suite("Summary")
struct SummaryTests {

    @Test("Produces a headline, verdict and non-empty prose")
    func buildsReadableSummary() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let summary = PlanSummary.build(
            document: document, findings: DiagnosticEngine.analyze(document))

        #expect(summary.headline.contains("completed in"))
        #expect(!summary.verdict.isEmpty)
        #expect(!summary.paragraphs.isEmpty)
        #expect(!summary.stats.isEmpty)
        for paragraph in summary.paragraphs {
            #expect(!paragraph.isEmpty)
            // Catches interpolation of an unset optional into user-facing text.
            #expect(!paragraph.contains("nil"))
            #expect(!paragraph.contains("Optional("))
        }
    }

    @Test("Mentions the spill when the plan spilled")
    func summaryMentionsSpill() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let summary = PlanSummary.build(
            document: document, findings: DiagnosticEngine.analyze(document))
        let prose = summary.paragraphs.joined(separator: " ").lowercased()
        #expect(prose.contains("memory") || prose.contains("disk"))
    }

    @Test("Stat tiles are uniquely keyed")
    func statsAreUnique() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let document = try Fixtures.document(name)
            let summary = PlanSummary.build(
                document: document, findings: DiagnosticEngine.analyze(document))
            #expect(Set(summary.stats.map(\.id)).count == summary.stats.count)
        }
    }
}

@Suite("Layout")
struct LayoutTests {

    @Test("Places every node exactly once")
    func placesAllNodes() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let layout = PlanLayoutEngine.layout(document)

        #expect(layout.nodes.count == document.allNodes.count)
        #expect(Set(layout.nodes.map(\.id)) == Set(document.allNodes.map(\.id)))
        #expect(layout.contentSize.width > 0)
        #expect(layout.contentSize.height > 0)
    }

    @Test("Siblings never overlap")
    func noOverlaps() throws {
        for name in ["sample-plan-spill", "sample-plan-misestimate"] {
            let layout = PlanLayoutEngine.layout(try Fixtures.document(name))
            for (a, b) in combinations(layout.nodes) where a.depth == b.depth {
                #expect(!a.frame.intersects(b.frame), "nodes \(a.id) and \(b.id) overlap")
            }
        }
    }

    @Test("Children sit below their parent and every node fits the canvas")
    func geometryIsSane() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let layout = PlanLayoutEngine.layout(document)

        for edge in layout.edges {
            let parent = try #require(layout.frame(of: edge.parentID))
            let child = try #require(layout.frame(of: edge.childID))
            #expect(child.minY > parent.maxY, "data should flow upward")
        }
        for node in layout.nodes {
            #expect(node.frame.maxX <= layout.contentSize.width)
            #expect(node.frame.maxY <= layout.contentSize.height)
        }
    }

    @Test("Edge count is node count minus the root")
    func edgeCount() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let layout = PlanLayoutEngine.layout(document)
        #expect(layout.edges.count == document.allNodes.count - 1)
    }

    private func combinations<T>(_ items: [T]) -> [(T, T)] {
        var pairs: [(T, T)] = []
        for i in items.indices {
            for j in items.index(after: i)..<items.endIndex {
                pairs.append((items[i], items[j]))
            }
        }
        return pairs
    }
}

@Suite("Formatting")
struct FormattingTests {

    @Test("Row counts collapse to compact units")
    func formatsRows() {
        #expect(Fmt.rows(0) == "0")
        #expect(Fmt.rows(912) == "912")
        #expect(Fmt.rows(48_300) == "48.3k")
        #expect(Fmt.rows(1_200_000) == "1.2M")
        #expect(Fmt.rows(nil) == "—")
    }

    @Test("Durations pick a sensible unit")
    func formatsDurations() {
        #expect(Fmt.duration(0.43) == "430 µs")
        #expect(Fmt.duration(12.4) == "12.4 ms")
        #expect(Fmt.duration(1_830) == "1.83 s")
        #expect(Fmt.duration(nil) == "—")
    }

    @Test("Estimation factors read as multipliers")
    func formatsFactors() {
        #expect(Fmt.factor(1.4) == "1.4x")
        #expect(Fmt.factor(60.2) == "60x")
    }
}
