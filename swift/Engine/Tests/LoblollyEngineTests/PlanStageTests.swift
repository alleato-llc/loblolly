import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Plan stages")
struct PlanStageTests {

    @Test("A plan is cut where a node has to finish first, in the order that happens")
    func sampleQuery() throws {
        let stages = try Fixtures.document("sample-plan-limit").stages
        #expect(stages.map(\.title) == [
            "Build a hash table of shop.products",
            "Build a hash table of shop.orders",
            "Join and group the rows",
            "Group the rows",
            "Sort the rows",
            "Return the rows",
        ])
        #expect(stages.map(\.number) == Array(1...6))
        // Both tables are probed by the stage that groups; then one feeds the next.
        #expect(stages.map(\.feeds) == [3, 3, 4, 5, 6, nil])
        // Three processes each ran the parallel part once: not a repeat.
        #expect(stages.allSatisfy { $0.repeats == nil })
    }

    @Test("Every node is in one stage, so shares and work add up to the plan's")
    func partition() throws {
        let names = try FileManager.default
            .contentsOfDirectory(atPath: Fixtures.plansDirectory.path)
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
        #expect(!names.isEmpty)
        for name in names {
            let document = try Fixtures.document(name)
            let stages = document.stages
            #expect(
                stages.flatMap(\.nodeIDs).sorted() == document.allNodes.map(\.id).sorted(),
                "\(name)")
            #expect(stages.last?.headID == document.root.id, "\(name)")
            #expect(stages.last?.feeds == nil, "\(name)")
            // What a stage feeds always finishes after it.
            for stage in stages.dropLast() {
                #expect((stage.feeds ?? 0) > stage.number, "\(name)")
            }
            let work = stages.compactMap(\.work).reduce(0, +)
            #expect(abs(work - document.totalWork) < 0.001, "\(name)")
            let share = stages.map(\.share).reduce(0, +)
            let nodes = document.allNodes.map { document.impact(of: $0) }.reduce(0, +)
            #expect(abs(share - nodes) < 0.0001, "\(name)")
        }
    }

    @Test("Subqueries come first, and a CTE says that it overlaps its reader")
    func subqueries() throws {
        let documents = try FileManager.default
            .contentsOfDirectory(atPath: Fixtures.plansDirectory.path)
            .filter { $0.hasSuffix(".json") }
            .map { try Fixtures.document(String($0.dropLast(5))) }
        var seen: Set<PlanStage.Ending> = []
        for document in documents {
            for stage in document.stages {
                seen.insert(stage.ending)
                let head = try #require(document.root.node(withID: stage.headID))
                #expect((stage.ending == .cte)
                    == (head.subplanName?.hasPrefix("CTE ") == true))
            }
        }
        // The fixtures cover these, so the loop above tested something.
        #expect(seen.isSuperset(of: [.cte, .initPlan, .bitmap, .hashTable, .sort, .result]))
    }

    @Test("A stage under a nested loop reports how often it ran")
    func repeats() throws {
        // Hand-written: the inner side is an aggregate run once per outer row,
        // the shape of a correlated LATERAL.
        let json = """
            [{"Plan": {"Node Type": "Nested Loop", "Join Type": "Inner",
              "Startup Cost": 0, "Total Cost": 100, "Plan Rows": 50, "Plan Width": 8,
              "Actual Startup Time": 0, "Actual Total Time": 60, "Actual Rows": 50, "Actual Loops": 1,
              "Plans": [
                {"Node Type": "Seq Scan", "Parent Relationship": "Outer", "Relation Name": "a",
                 "Startup Cost": 0, "Total Cost": 10, "Plan Rows": 50, "Plan Width": 4,
                 "Actual Startup Time": 0, "Actual Total Time": 5, "Actual Rows": 50, "Actual Loops": 1},
                {"Node Type": "Aggregate", "Strategy": "Plain", "Parent Relationship": "Inner",
                 "Startup Cost": 1, "Total Cost": 1.5, "Plan Rows": 1, "Plan Width": 4,
                 "Actual Startup Time": 1, "Actual Total Time": 1, "Actual Rows": 1, "Actual Loops": 50,
                 "Plans": [
                   {"Node Type": "Seq Scan", "Parent Relationship": "Outer", "Relation Name": "b",
                    "Startup Cost": 0, "Total Cost": 1, "Plan Rows": 3, "Plan Width": 4,
                    "Actual Startup Time": 0, "Actual Total Time": 0.5, "Actual Rows": 3, "Actual Loops": 50}
                 ]}
              ]}, "Execution Time": 61}]
            """
        let stages = try ExplainParser.parse(json: json).stages
        #expect(stages.map(\.title) == ["Aggregate the rows of b", "Join and return the rows"])
        #expect(stages[0].repeats == 50)
        #expect(stages[0].rows == 50)
        #expect(stages[1].repeats == nil)
    }
}
