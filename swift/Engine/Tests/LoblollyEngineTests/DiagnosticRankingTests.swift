import Foundation
import Testing
@testable import LoblollyEngine

/// What the findings list leads with, and what the verdict says.
@Suite("Ranking")
struct DiagnosticRankingTests {

    private func scan(
        _ extra: String, rows: Int = 100, loops: Int = 1, type: String = "Seq Scan"
    ) -> String {
        """
        {"Node Type": "\(type)", "Relation Name": "t", "Alias": "t",
         "Startup Cost": 0, "Total Cost": 10, "Plan Rows": \(rows), "Plan Width": 8,
         "Actual Startup Time": 0, "Actual Total Time": 1,
         "Actual Rows": \(rows), "Actual Loops": \(loops), \(extra)}
        """
    }

    private func findings(_ node: String) throws -> [Diagnostic] {
        DiagnosticEngine.analyze(try ExplainParser.parse(json: "[{\"Plan\": \(node)}]"))
    }

    @Test("A small scan repeated many times counts for all of its rows")
    func loopedScan() throws {
        let document = try Fixtures.document("rule-looped-seqscan")
        let scan = try #require(document.allNodes.first { $0.alias == "s" })
        // 500 rows a time is under the threshold; 200 times over is not.
        #expect((scan.metrics.rowsRemovedByFilter ?? 0) < RuleSettings()[.seqScanRows])
        let finding = try #require(DiagnosticEngine.analyze(document)
            .first { $0.rule == .sequentialScan })
        #expect(finding.nodeID == scan.id)
        #expect(finding.detail.contains("Read 100k rows"))
        #expect(finding.detail.contains("over 200 runs"))
    }

    @Test("A scan that keeps most of what it reads is not reported")
    func usefulScan() throws {
        #expect(!(try findings(scan("\"Rows Removed by Filter\": 20000", rows: 60_000)))
            .contains { $0.rule == .sequentialScan })
    }

    @Test("Heap fetches are compared with every loop's rows")
    func heapFetchesAcrossLoops() throws {
        // 1,500 fetches against 200 rows looks total; against 40,000 it is 4%.
        #expect(!(try findings(scan(
            "\"Index Name\": \"i\", \"Heap Fetches\": 1500",
            rows: 200, loops: 200, type: "Index Only Scan")))
            .contains { $0.rule == .heapFetches })
    }

    /// A trigram index rechecks every match, however exact the bitmap.
    @Test("A recheck over an exact bitmap is not blamed on memory")
    func exactRecheck() throws {
        #expect(!(try findings(scan(
            "\"Rows Removed by Index Recheck\": 181, \"Exact Heap Blocks\": 21, "
                + "\"Lossy Heap Blocks\": 0",
            type: "Bitmap Heap Scan"))).contains { $0.rule == .lossyBitmap })
    }

    @Test("A hash that spilled is reported once, not again as temp files")
    func spillReportedOnce() throws {
        let rules = DiagnosticEngine.analyze(try Fixtures.document("rule-hashspill")).map(\.rule)
        #expect(rules.contains(.hashSpill))
        #expect(!rules.contains(.tempFiles))
    }

    @Test("Waiting on a child's reads is not a node's own wait")
    func inheritedIO() throws {
        let document = try ExplainParser.parse(json: """
            [{"Plan": {"Node Type": "Aggregate", "Strategy": "Plain",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 110,
              "Actual Rows": 1, "Actual Loops": 1,
              "Shared Read Blocks": 50000, "Shared I/O Read Time": 80, "Plans": [
              {"Node Type": "Seq Scan", "Relation Name": "t", "Alias": "t",
               "Startup Cost": 0, "Total Cost": 90, "Plan Rows": 1000, "Plan Width": 8,
               "Actual Startup Time": 0, "Actual Total Time": 100,
               "Actual Rows": 1000, "Actual Loops": 1,
               "Shared Read Blocks": 50000, "Shared I/O Read Time": 80}]}}]
            """)
        #expect(document.root.metrics.exclusiveIOReadTime == 0)
        #expect(MetricGuide.present(.ioReadTime, for: document.root, in: document) == nil)
        #expect(DiagnosticEngine.analyze(document).filter { $0.rule == .ioBound }
            .map(\.nodeID) == [document.root.children[0].id])
    }

    @Test("The same finding on many partitions is one finding")
    func partitions() throws {
        let document = try Fixtures.document("rule-partition-discard")
        let scans = DiagnosticEngine.analyze(document).filter { $0.rule == .sequentialScan }
        let finding = try #require(scans.first)
        #expect(scans.count == 1)
        #expect(finding.affectedNodeIDs.count > 10)
        #expect(finding.title.contains("more partitions"))
    }

    @Test("Partition scans link to the table as the query names it")
    func partitionLinks() throws {
        let document = try Fixtures.document("rule-partition-discard")
        let sql = "select e.* from shop.events e where e.customer_id = 42"
        let index = QueryLinkIndex.build(document: document, query: sql)
        for node in document.allNodes where node.kind == .seqScan {
            #expect(index.ranges(for: node.id, in: sql).contains { $0.role == .relation })
        }
    }

    /// Something always does most of the work, including in a query that could
    /// not be faster.
    @Test("A hotspot by itself does not condemn a plan")
    func hotspotVerdict() throws {
        let document = try ExplainParser.parse(json: """
            [{"Plan": {"Node Type": "Aggregate", "Strategy": "Plain",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 24,
              "Actual Rows": 1, "Actual Loops": 1,
              "Plans": [\(scan("\"Parent Relationship\": \"Outer\"")
                .replacingOccurrences(of: "\"Actual Total Time\": 1", with: "\"Actual Total Time\": 20"))]}}]
            """)
        let findings = DiagnosticEngine.analyze(document)
        #expect(findings.map(\.rule) == [.hotspot])
        let summary = PlanSummary.build(document: document, findings: findings)
        #expect(summary.verdictSeverity == .info)
        #expect(!summary.paragraphs.contains { $0.contains("Highest-value") })
    }

    @Test("Highest-value changes lead with the largest share")
    func recommendationsByValue() throws {
        let document = try Fixtures.document("sample-plan-spill")
        func finding(_ advice: String, _ severity: Severity, share: Double, node: Int) -> Diagnostic {
            Diagnostic(rule: .diskSort, severity: severity, title: "t", detail: "d",
                       recommendation: advice, nodeID: node, metric: nil, share: share)
        }
        let summary = PlanSummary.build(document: document, findings: [
            finding("Small.", .high, share: 0, node: 1),
            finding("Large.", .moderate, share: 0.6, node: 2),
        ])
        #expect(summary.paragraphs.last == "Highest-value changes: (1) Large. (2) Small.")
    }

    @Test("Workers are planned until something has run")
    func workerWording() throws {
        func workers(_ extra: String) throws -> MetricPresentation {
            let document = try ExplainParser.parse(json: """
                [{"Plan": {"Node Type": "Gather", "Startup Cost": 0, "Total Cost": 1,
                  "Plan Rows": 1, "Plan Width": 4, "Workers Planned": 2\(extra)}}]
                """)
            return try #require(
                MetricGuide.present(.workers, for: document.root, in: document))
        }
        let planned = try workers("")
        #expect(planned.value == "2 planned")
        #expect(planned.severity == nil)
        #expect(!planned.explanation.contains("pool"))

        let ran = try workers(", \"Workers Launched\": 2")
        #expect(ran.value == "2 of 2")
        #expect(ran.explanation.contains("1 in 3"))
    }

    @Test("A column named like a keyword links to the query")
    func keywordColumnLinks() throws {
        let document = try ExplainParser.parse(json: "[{\"Plan\": \(scan("\"Filter\": \"(t.key = 1)\""))}]")
        let sql = "SELECT 1 FROM t WHERE t.key = 1"
        let ranges = QueryLinkIndex.build(document: document, query: sql)
            .ranges(for: document.root.id, in: sql)
        #expect(ranges.contains {
            $0.role == .condition && (sql as NSString).substring(with: $0.range) == "t.key"
        })
    }

    @Test("Join types say which rows survive")
    func joinTypes() throws {
        for (type, expected) in [("Left", "first input even when"),
                                 ("Right", "second input even when"),
                                 ("Semi", "at most once"), ("Anti", "match nothing"),
                                 ("Full", "both inputs")] {
            let document = try ExplainParser.parse(json: """
                [{"Plan": {"Node Type": "Hash Join", "Join Type": "\(type)",
                  "Startup Cost": 0, "Total Cost": 1, "Plan Rows": 1, "Plan Width": 4}}]
                """)
            #expect(NodeGuide.explain(document.root).whatItIs.contains(expected), "\(type)")
        }
    }
}
