import Foundation
import Testing
@testable import LoblollyEngine

/// Covers logic that used to live in views and was unreachable from here.
///
/// Each of these was a view comparing domain numbers, filtering domain data or
/// parsing server output. The point of moving them is not tidiness — it is that
/// they can now be asserted on.
@Suite("Layering")
struct LayeringTests {

    static let allFixtures = [
        "sample-plan-spill", "sample-plan-misestimate", "sample-plan-recursive",
        "sample-plan-partitions", "sample-plan-limit", "sample-plan-estimates-only",
    ]

    // MARK: Estimate severity — one verdict, four surfaces

    /// The card, the finding and the inspector row all read `estimateSeverity`.
    /// If it ever disagrees with the findings list, the canvas shows a red
    /// badge for something the analysis suppressed — which has happened twice.
    @Test("Badge severity and finding severity agree exactly", arguments: allFixtures)
    func badgeAgreesWithFindings(name: String) throws {
        let document = try Fixtures.document(name)
        let findings = DiagnosticEngine.analyze(document)
            .filter { $0.rule == .rowMisestimate }

        for node in document.allNodes {
            let badge = document.estimateSeverity(for: node)
            let finding = findings.first { $0.affectedNodeIDs.contains(node.id) }
            #expect((badge == nil) == (finding == nil), "\(node.title)")
            // Findings merged across partitions carry the worst one's severity.
            if finding?.affectedNodeIDs.count == 1 {
                #expect(badge == finding?.severity, "\(node.title)")
            }
        }
    }

    @Test("Severity bands follow the shared thresholds")
    func severityBands() throws {
        let document = try Fixtures.document("sample-plan-misestimate")

        for node in document.allNodes {
            guard let severity = document.estimateSeverity(for: node),
                  let factor = node.metrics.estimationFactor else { continue }
            #expect(factor >= document.rules[.misestimateFactor])
            if !node.metrics.estimateWasLow {
                #expect(severity == .moderate, "an overestimate is the mild direction")
            } else if factor >= ExplainDocument.extremeMisestimateFactor {
                #expect(severity == .critical)
            } else if factor >= ExplainDocument.severeMisestimateFactor {
                #expect(severity == .high)
            } else {
                #expect(severity == .moderate)
            }
        }
    }

    @Test("A big error on a handful of rows is not worth flagging")
    func smallRowCountsAreIgnored() throws {
        // 50x off, but only 50 rows ever existed -- both figures are tiny, so
        // the multiplier is noise and the card must not shout about it.
        let json = """
            [{"Plan": {
              "Node Type": "Seq Scan", "Relation Name": "t", "Alias": "t",
              "Startup Cost": 0, "Total Cost": 1, "Plan Rows": 1, "Plan Width": 4,
              "Actual Startup Time": 0, "Actual Total Time": 1,
              "Actual Rows": 50, "Actual Loops": 1}}]
            """
        let document = try ExplainParser.parse(json: json)
        let scan = try #require(document.allNodes.first)
        #expect((scan.metrics.estimationFactor ?? 0) >= document.rules[.misestimateFactor])
        #expect(max(scan.metrics.actualRows ?? 0, scan.metrics.planRows)
                < document.rules[.misestimateRows])
        #expect(document.estimateSeverity(for: scan) == nil)
    }

    @Test("An error the LIMIT caused is not the planner's fault")
    func limitTruncationHasNoSeverity() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let sort = try #require(document.allNodes.first { $0.kind == .sort })
        #expect((sort.metrics.estimationFactor ?? 0) >= 100)
        #expect(document.estimateSeverity(for: sort) == nil)
    }

    // MARK: Raw-field exclusions derived from MetricKind

    /// The inspector's raw dump must not repeat a field it already renders as a
    /// metric. It used to keep its own hand-written list of 22 key names.
    @Test("No EXPLAIN key is both a metric and a raw field", arguments: allFixtures)
    func rawFieldsDoNotDuplicateMetrics(name: String) throws {
        let document = try Fixtures.document(name)

        for node in document.allNodes {
            let rendered = Set(
                MetricGuide.metrics(for: node, in: document)
                    .flatMap(\.kind.sourceKeys))
            let rawShown = node.raw.keys
                .filter { !MetricGuide.keysShownElsewhere.contains($0) }

            for key in rawShown {
                #expect(!rendered.contains(key),
                        "\(key) is shown as a metric and again as a raw field")
            }
        }
    }

    @Test("Structural and header keys never reach the raw dump", arguments: allFixtures)
    func structuralKeysAreExcluded(name: String) throws {
        let document = try Fixtures.document(name)
        let mustBeHidden = ["Plans", "Node Type", "Relation Name", "Alias", "Output"]

        for node in document.allNodes {
            let rawShown = Set(node.raw.keys
                .filter { !MetricGuide.keysShownElsewhere.contains($0) })
            for key in mustBeHidden {
                #expect(!rawShown.contains(key))
            }
            // Conditions have their own section.
            for key in PlanNode.conditionKeys {
                #expect(!rawShown.contains(key))
            }
        }
    }

    @Test("Output columns are read through the model, and parse")
    func outputColumns() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let scan = try #require(document.allNodes.first {
            $0.kind == .seqScan && $0.relationName == "products"
        })
        #expect(scan.outputColumns.contains("p.name"))
    }

    // MARK: Glossary search

    @Test("Searching the bodies finds nodes by symptom, not just by name")
    func searchMatchesBodies() {
        // The documented promise: half-remembering a symptom should be enough.
        let spilled = NodeGuide.search("work_mem").map(\.title)
        #expect(spilled.contains("Sort"))
        #expect(spilled.contains("Hash Join"))

        // Names still work.
        #expect(NodeGuide.search("bitmap").allSatisfy {
            $0.title.lowercased().contains("bitmap")
        })
    }

    @Test("Search is case- and whitespace-insensitive, and empty means all")
    func searchNormalises() {
        #expect(NodeGuide.search("").count == NodeGuide.glossary.count)
        #expect(NodeGuide.search("   ").count == NodeGuide.glossary.count)
        #expect(NodeGuide.search("  SoRt  ").map(\.title)
            == NodeGuide.search("sort").map(\.title))
        #expect(NodeGuide.search("zzzznotathing").isEmpty)
    }

    // MARK: Server version parsing

    @Test("The version banner is reduced to product and release")
    func shortVersion() {
        let info = ServerInfo(
            version: "PostgreSQL 17.10 (Debian 17.10-1.pgdg13+1) on "
                + "aarch64-unknown-linux-gnu, compiled by gcc 14.2.0, 64-bit",
            currentDatabase: "loblolly", currentUser: "loblolly",
            workMem: "4MB", sharedBuffers: "256MB", trackIOTiming: true)
        #expect(info.shortVersion == "PostgreSQL 17.10")
    }

    @Test("A short or empty banner does not crash or truncate wrongly")
    func shortVersionEdgeCases() {
        func info(_ version: String) -> ServerInfo {
            ServerInfo(
                version: version, currentDatabase: "d", currentUser: "u",
                workMem: "4MB", sharedBuffers: "256MB", trackIOTiming: false)
        }
        #expect(info("").shortVersion == "")
        #expect(info("PostgreSQL").shortVersion == "PostgreSQL")
        #expect(info("  PostgreSQL   18.1  ").shortVersion == "PostgreSQL 18.1")
    }
}
