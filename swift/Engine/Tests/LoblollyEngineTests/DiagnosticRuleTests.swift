import Foundation
import Testing
@testable import LoblollyEngine

/// One test per diagnostic rule, asserting it fires when it should.
///
/// The existing suites check the *pipeline* — that findings are ranked, unique
/// and point at real nodes. This checks the rules themselves, which were
/// previously covered only by a negative assertion in `EstimatesOnlyTests`
/// (that they stay silent without ANALYZE). Fourteen of the eighteen had no
/// test that they ever fire at all.
///
/// Every rule has two plans captured from Postgres in `fixtures/rules/`: one with
/// its problem, and one after the remedy. The hand-built plans further down are
/// unit tests of rule arithmetic, where a minimal plan states the input more
/// clearly than a large real one.
@Suite("Diagnostic rules")
struct DiagnosticRuleTests {

    private func findings(_ json: String) throws -> [Diagnostic] {
        DiagnosticEngine.analyze(try ExplainParser.parse(json: json))
    }

    private func fixtureFindings(_ name: String) throws -> [Diagnostic] {
        DiagnosticEngine.analyze(try Fixtures.document(name))
    }

    private func expectFires(_ rule: RuleID, in findings: [Diagnostic],
                             _ comment: Comment? = nil) -> Diagnostic? {
        let match = findings.first { $0.rule == rule }
        #expect(match != nil, comment ?? "\(rule) did not fire")
        return match
    }

    // MARK: Every rule, on real plans

    /// A new rule fails here until `scripts/capture_rules.py` has a plan for it.
    @Test("Fires on the real thing, and not once it is dealt with",
          arguments: RuleID.allCases)
    func firesOnlyWhileThereIsAProblem(rule: RuleID) throws {
        let before = DiagnosticEngine.analyze(try Fixtures.rulePlan(rule, fires: true))
        let after = DiagnosticEngine.analyze(try Fixtures.rulePlan(rule, fires: false))
        #expect(before.contains { $0.rule == rule })
        #expect(!after.contains { $0.rule == rule })
    }

    /// The quiet plan is the same sort with exactly the `work_mem` advised.
    @Test("The work_mem advised for a sort is enough for it")
    func advisedWorkMemIsEnough() throws {
        let findings = DiagnosticEngine.analyze(try Fixtures.rulePlan(.diskSort, fires: true))
        let advice = findings.first { $0.rule == .diskSort }?.recommendation
        let setting = try Fixtures.rulePlan(.diskSort, fires: false).settings["work_mem"]
        let workMem = try #require(setting)
        #expect(advice?.contains("work_mem = '\(workMem)'") == true)
    }

    // MARK: Rules with a captured real plan

    /// `work_mem` forced to 64kB, so the hash table is partitioned to disk.
    @Test("hashSpill fires when the hash table needs multiple batches")
    func hashSpill() throws {
        let found = try expectFires(.hashSpill, in: try fixtureFindings("rule-hashspill"))
        #expect(found?.severity ?? .info >= .moderate)
        #expect(found?.recommendation?.contains("work_mem") == true)
    }

    /// `max_parallel_workers = 0`, so the plan is costed for workers that never
    /// arrive.
    @Test("parallelShortfall fires when fewer workers start than planned")
    func parallelShortfall() throws {
        let document = try Fixtures.document("rule-parallelshortfall")
        let node = try #require(document.allNodes.first {
            ($0.metrics.workersLaunched ?? 0) < ($0.metrics.workersPlanned ?? 0)
        })
        #expect(node.metrics.workersLaunched == 0)

        let found = try expectFires(.parallelShortfall, in: DiagnosticEngine.analyze(document))
        #expect(found?.nodeID == node.id)
        // Zero workers is the worse case and is graded accordingly.
        #expect(found?.severity == .moderate)
    }

    /// `jit_above_cost = 0` forces compilation on a query too short to benefit.
    @Test("jitOverhead fires when compilation dominates a short query")
    func jitOverhead() throws {
        let document = try Fixtures.document("rule-jit")
        #expect(document.jit != nil, "fixture should carry a JIT section")

        let jitTime = document.jit?["Timing"]?.objectValue?["Total"]?.doubleValue ?? 0
        let execution = document.executionTime ?? 0
        // Only assert the rule when the capture actually hit the threshold;
        // JIT cost varies with the machine.
        if execution > 0, jitTime / execution >= 0.20 {
            _ = try expectFires(.jitOverhead, in: DiagnosticEngine.analyze(document))
        }
    }

    /// Hash and merge joins disabled, forcing a nested loop.
    @Test("A forced nested loop parses and is classified")
    func nestedLoopPlan() throws {
        let document = try Fixtures.document("rule-nestedloop")
        let loop = try #require(document.allNodes.first { $0.kind == .nestedLoop })
        #expect(loop.innerChild != nil)
        // The blowup rule needs both a high iteration count and real time in
        // the inner side, so it may or may not fire here. What must hold is
        // that nothing crashes and the loop is understood.
        #expect(NodeGuide.explain(loop).whatToWatch.contains("inner side"))
    }

    // MARK: Arithmetic, on minimal plans

    @Test("heapFetches fires when an index-only scan visits the heap")
    func heapFetches() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Index Only Scan", "Relation Name": "orders", "Alias": "o",
              "Index Name": "orders_pkey",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1000, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 50,
              "Actual Rows": 10000, "Actual Loops": 1, "Heap Fetches": 8000}}]
            """
        let found = try expectFires(.heapFetches, in: try findings(json))
        #expect(found?.recommendation?.contains("VACUUM") == true)
        // 80% of rows hit the heap, so it is not really an index-only scan.
        #expect(found?.severity == .moderate)
    }

    @Test("lossyBitmap fires when the bitmap degrades to page granularity")
    func lossyBitmap() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Bitmap Heap Scan", "Relation Name": "orders", "Alias": "o",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1000, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 50,
              "Actual Rows": 1000, "Actual Loops": 1,
              "Exact Heap Blocks": 500, "Lossy Heap Blocks": 4000,
              "Rows Removed by Index Recheck": 250000}}]
            """
        let found = try expectFires(.lossyBitmap, in: try findings(json))
        #expect(found?.recommendation?.contains("work_mem") == true)
    }

    @Test("filterDiscard fires when a node throws away almost everything it reads")
    func filterDiscard() throws {
        // Not a Seq Scan: that has its own rule. This is the generic case.
        let json = """
            [{"Plan": {
              "Node Type": "Index Scan", "Relation Name": "orders", "Alias": "o",
              "Index Name": "orders_placed_at_idx",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 100, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 50,
              "Actual Rows": 100, "Actual Loops": 1,
              "Rows Removed by Filter": 400000}}]
            """
        let found = try expectFires(.filterDiscard, in: try findings(json))
        #expect(found?.title.contains("%") == true)
    }

    @Test("joinFilterDiscard fires when a join discards most candidate pairs")
    func joinFilterDiscard() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Nested Loop", "Join Type": "Inner",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 10, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 500,
              "Actual Rows": 10, "Actual Loops": 1,
              "Rows Removed by Join Filter": 2000000}}]
            """
        let found = try expectFires(.joinFilterDiscard, in: try findings(json))
        #expect(found?.severity ?? .info >= .moderate, "2M discarded pairs is not minor")
        #expect(found?.recommendation?.contains("index") == true)
    }

    @Test("memoizeIneffective fires when the cache mostly misses")
    func memoizeIneffective() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Memoize",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 50,
              "Actual Rows": 1, "Actual Loops": 1,
              "Cache Hits": 100, "Cache Misses": 9900}}]
            """
        let found = try expectFires(.memoizeIneffective, in: try findings(json))
        #expect(found?.metric == "1%")
        // The keys come from the outer side. Analyzing the inner relation, tried on
        // a real server, changes nothing.
        #expect(found?.recommendation?.contains("outer side") == true)
    }

    @Test("ioBound fires when a node spends its time waiting on reads")
    func ioBound() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Seq Scan", "Relation Name": "order_items", "Alias": "oi",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1000, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 100,
              "Actual Rows": 1000, "Actual Loops": 1,
              "Shared Read Blocks": 50000, "I/O Read Time": 80}}]
            """
        let found = try expectFires(.ioBound, in: try findings(json))
        #expect(found?.detail.contains("shared buffers") == true)
    }

    @Test("planningDominates fires when planning outlasts execution")
    func planningDominates() throws {
        let json = """
            [{"Plan": {"Node Type": "Result",
              "Startup Cost": 0, "Total Cost": 1, "Plan Rows": 1, "Plan Width": 4,
              "Actual Startup Time": 0, "Actual Total Time": 0.5,
              "Actual Rows": 1, "Actual Loops": 1},
              "Planning Time": 40.0, "Execution Time": 1.6}]
            """
        let found = try expectFires(.planningDominates, in: try findings(json))
        // Against next to nothing, any planning at all is the longer of the two.
        let quick = json.replacingOccurrences(of: "1.6", with: "0.6")
        #expect(!(try findings(quick)).contains { $0.rule == .planningDominates })
        #expect(found?.recommendation?.contains("prepared statement") == true)
    }

    @Test("triggerOverhead fires when triggers take a real share of runtime")
    func triggerOverhead() throws {
        let json = """
            [{"Plan": {"Node Type": "ModifyTable",
              "Startup Cost": 0, "Total Cost": 10, "Plan Rows": 1, "Plan Width": 4,
              "Actual Startup Time": 0, "Actual Total Time": 100,
              "Actual Rows": 0, "Actual Loops": 1},
              "Triggers": [
                {"Trigger Name": "audit_orders", "Relation": "orders",
                 "Time": 60.0, "Calls": 1000}],
              "Execution Time": 100.0}]
            """
        let found = try expectFires(.triggerOverhead, in: try findings(json))
        #expect(found?.detail.contains("audit_orders") == true)
        #expect(found?.recommendation?.contains("foreign key") == true)
    }

    @Test("sequentialScan fires on a wasteful scan and names the table")
    func sequentialScan() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Seq Scan", "Relation Name": "orders", "Schema": "shop",
              "Alias": "o", "Filter": "(status = 'refunded'::text)",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 3000, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 100,
              "Actual Rows": 3000, "Actual Loops": 1,
              "Rows Removed by Filter": 597000}}]
            """
        let found = try expectFires(.sequentialScan, in: try findings(json))
        #expect(found?.title.contains("shop.orders") == true)
        #expect(found?.recommendation?.contains("index") == true)
        // 99.5% discarded on 600k rows is not a minor note.
        #expect(found?.severity ?? .info >= .moderate)
    }

    // MARK: Quiet when they should be

    @Test("Heap fetches and temporary files need an amount worth a word", arguments: [
        ("Index Only Scan", "\"Heap Fetches\": 999", RuleID.heapFetches, false),
        ("Index Only Scan", "\"Heap Fetches\": 1000", .heapFetches, true),
        ("Materialize", "\"Temp Written Blocks\": 127", .tempFiles, false),
        ("Materialize", "\"Temp Written Blocks\": 128", .tempFiles, true)
    ])
    func smallAmounts(type: String, field: String, rule: RuleID, fires: Bool) throws {
        let json = """
            [{"Plan": {
              "Node Type": "\(type)",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 1000, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 50,
              "Actual Rows": 1000, "Actual Loops": 1, \(field)}}]
            """
        #expect(try findings(json).contains { $0.rule == rule } == fires)
    }

    /// The mirror of the above: a healthy plan must produce nothing. A rule
    /// that fires on everything is as useless as one that never fires.
    @Test("A clean plan raises no findings")
    func healthyPlanIsSilent() throws {
        let json = """
            [{"Plan": {
              "Node Type": "Index Scan", "Relation Name": "orders", "Alias": "o",
              "Index Name": "orders_pkey", "Index Cond": "(order_id = 42)",
              "Startup Cost": 0.42, "Total Cost": 8.44,
              "Plan Rows": 1, "Plan Width": 24,
              "Actual Startup Time": 0.02, "Actual Total Time": 0.03,
              "Actual Rows": 1, "Actual Loops": 1,
              "Shared Hit Blocks": 4},
              "Planning Time": 0.1, "Execution Time": 0.05}]
            """
        #expect(try findings(json).isEmpty)
    }

    @Test("Every rule that fires carries a title and a measurement")
    func findingsAreWellFormed() throws {
        for name in ["rule-hashspill", "rule-parallelshortfall",
                     "rule-nestedloop", "rule-jit"] {
            for finding in try fixtureFindings(name) {
                #expect(!finding.title.isEmpty)
                #expect(!finding.detail.isEmpty)
                #expect(!finding.title.contains("Optional("))
                #expect(!finding.detail.contains("Optional("))
                #expect(!finding.detail.contains("nil"))
            }
        }
    }
}
