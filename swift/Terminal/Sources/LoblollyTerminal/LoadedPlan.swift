import Foundation
import LoblollyEngine

/// A plan with everything worked out from it, ready to show.
struct LoadedPlan: Sendable {
    let document: ExplainDocument
    let findings: [Diagnostic]
    let summary: PlanSummary
    let stages: [PlanStage]
    let pipeline: QueryPipeline
    let links: QueryLinkIndex

    init(
        document: ExplainDocument, rules: RuleSettings = RuleSettings(),
        statistics: ServerStatistics = .notCollected
    ) {
        var document = document
        document.rules = rules
        self.document = document
        findings = DiagnosticEngine.analyze(document)
        summary = PlanSummary.build(document: document, findings: findings)
        stages = document.stages
        pipeline = QueryPipeline(document: document, statistics: statistics)
        links = document.queryText.map { .build(document: document, query: $0) } ?? .empty
    }

    init(json: String, rules: RuleSettings = RuleSettings()) throws {
        try self.init(document: ExplainParser.parse(
            json: json, query: PlanArchive.queryText(in: json)), rules: rules)
    }

    func report(name: String) -> QueryReport {
        QueryReport(name: name, document: document, findings: findings)
    }

    func findings(on nodeID: Int) -> [Diagnostic] {
        findings.filter { $0.nodeID == nodeID || $0.affectedNodeIDs.contains(nodeID) }
    }

    func worstSeverity(on nodeID: Int) -> Severity? {
        findings(on: nodeID).map(\.severity).max()
    }
}
