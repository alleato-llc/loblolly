import Foundation
import Testing
@testable import LoblollyEngine

/// The plain-`EXPLAIN` path, where there are no measurements at all.
///
/// Half the app's vocabulary -- self time, rows produced, estimate accuracy,
/// spills, buffer reads -- simply does not exist without ANALYZE. The risk is
/// not that it crashes but that it quietly shows zeros and empty sections as if
/// they were findings, so these assert on what must be *absent* as much as on
/// what is present. The fixture is real `EXPLAIN (VERBOSE, COSTS, BUFFERS,
/// SETTINGS, FORMAT JSON)` output, captured with the exact option string the
/// app sends when ANALYZE is switched off.
@Suite("Estimates-only plans")
struct EstimatesOnlyTests {

    private func document() throws -> ExplainDocument {
        try Fixtures.document("sample-plan-estimates-only")
    }

    @Test("Parses, and knows it has no measurements")
    func parses() throws {
        let document = try document()
        #expect(!document.hasActuals)
        #expect(document.allNodes.count == 12)
        #expect(document.executionTime == nil)
        #expect(document.root.metrics.totalCost > 0)
        // Cost-only plans still carry the planner's settings.
        #expect(!document.settings.isEmpty)
    }

    @Test("Says so, and stays quiet about what it cannot know")
    func diagnostics() throws {
        let document = try document()
        let findings = DiagnosticEngine.analyze(document)

        let notice = try #require(findings.first { $0.rule == .noAnalyze })
        #expect(notice.severity == .info)
        #expect(notice.recommendation?.contains("ANALYZE") == true)

        // Every measurement-dependent rule must stay silent rather than firing
        // on absent or zero data.
        let measured: Set<RuleID> = [
            .hotspot, .rowMisestimate, .diskSort, .hashSpill, .tempFiles,
            .heapFetches, .lossyBitmap, .nestedLoopBlowup, .filterDiscard,
            .joinFilterDiscard, .ioBound, .memoizeIneffective, .parallelShortfall,
        ]
        for finding in findings {
            #expect(!measured.contains(finding.rule),
                    "\(finding.rule) fired without any actuals: \(finding.title)")
        }
    }

    @Test("Summary reads as an estimate, not a measurement")
    func summary() throws {
        let document = try document()
        let summary = PlanSummary.build(
            document: document, findings: DiagnosticEngine.analyze(document))

        // No wall time to report, so the headline must not invent one.
        #expect(!summary.headline.contains("completed in"))
        #expect(summary.headline.contains("Estimated cost"))
        #expect(summary.verdict.contains("Estimates only"))

        for text in summary.paragraphs + [summary.headline, summary.verdict] {
            #expect(!text.contains("Optional("))
            #expect(!text.contains("nil"))
            // Prose must not talk about time when none was measured. A bare
            // em-dash is fine -- it is ordinary punctuation here -- but the
            // placeholder `Fmt` returns for a missing number never should be
            // sitting next to a unit.
            #expect(!text.contains("— ms"))
            #expect(!text.contains("0 ms"))
            #expect(!text.lowercased().contains("execution time"))
            #expect(!text.lowercased().contains("of runtime"))
        }
        // The shape paragraph works without actuals and should still be there.
        #expect(summary.paragraphs.contains { $0.contains("plan has 12 nodes") })
    }

    @Test("Stat tiles omit anything that needs measurement")
    func statTiles() throws {
        let document = try document()
        let summary = PlanSummary.build(
            document: document, findings: DiagnosticEngine.analyze(document))
        let labels = Set(summary.stats.map(\.label))

        #expect(labels.contains("Plan nodes"))
        #expect(!labels.contains("Execution"))
        #expect(!labels.contains("Hotspot"))
        #expect(!labels.contains("Worst estimate"))
        // All-zero node buffers must not be shown as if something was read.
        #expect(!labels.contains("Buffers read"))
        #expect(!labels.contains("Temp files"))

        for stat in summary.stats {
            #expect(!stat.explanation.isEmpty)
        }
    }

    @Test("Metric rows fall back to cost, and drop the measured ones")
    func metrics() throws {
        let document = try document()

        for node in document.allNodes {
            let kinds = Set(MetricGuide.metrics(for: node, in: document).map(\.kind))

            // Present: what the planner predicted.
            #expect(kinds.contains(.estimatedRows))
            #expect(kinds.contains(.estimatedCost))

            // Absent: everything that requires the query to have run.
            for measured in [MetricKind.selfTime, .totalTime, .shareOfWork,
                             .rowsProduced, .timesExecuted, .totalRows,
                             .estimateError, .sortMethod, .hashBatches] {
                #expect(!kinds.contains(measured),
                        "\(measured) offered on \(node.title) with no actuals")
            }
        }

        // The "was the prediction right?" section has nothing to say, so it
        // must not render as an empty heading.
        let groups = MetricGuide.groupedMetrics(for: document.root, in: document)
            .map(\.group)
        #expect(groups.contains(.predicted))
        #expect(!groups.contains(.accuracy))
        #expect(!groups.contains(.measured))
    }

    @Test("Canvas weighting falls back to estimated cost")
    func canvasImpact() throws {
        let document = try document()

        // With no timings, node prominence has to come from cost, or every card
        // would render identically flat.
        let impacts = document.allNodes.map { document.impact(of: $0) }
        #expect(impacts.contains { $0 > 0 }, "every node had zero weight")
        for impact in impacts {
            #expect(impact >= 0 && impact <= 1)
        }

        // Time-based share is genuinely unavailable and must report zero
        // rather than a misleading number.
        #expect(document.totalWork == 0)
        #expect(document.allNodes.allSatisfy { document.timeShare(of: $0) == 0 })
    }

    @Test("Layout and query linking are unaffected")
    func layoutAndLinking() throws {
        let document = try document()

        let layout = PlanLayoutEngine.layout(document)
        #expect(layout.nodes.count == document.allNodes.count)
        #expect(layout.contentSize.width > 0)
        // Edge thickness falls back to estimated rows.
        #expect(layout.maxEdgeRows > 0)

        let sql = """
            SELECT p.name, sum(oi.quantity) AS units
            FROM shop.order_items oi
            JOIN shop.products p ON p.product_id = oi.product_id
            JOIN shop.orders   o ON o.order_id   = oi.order_id
            WHERE o.status = 'delivered'
            GROUP BY p.name ORDER BY units DESC LIMIT 20;
            """
        let index = QueryLinkIndex.build(document: document, query: sql)
        #expect(!index.isEmpty)
    }

    @Test("Node explanations do not depend on measurements")
    func nodeGuideWorks() throws {
        let document = try document()
        for node in document.allNodes where node.kind != .other {
            let explanation = NodeGuide.explain(node)
            #expect(explanation.title == node.title)
            #expect(!explanation.whatItIs.isEmpty)
        }
    }
}
