import Foundation
import LoblollyEngine
import LoblollyPostgres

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

    /// Runs the statement, or only plans it, and times the steps before that.
    static func explaining(
        _ sql: String, analyze: Bool, on connection: Connection, rules: RuleSettings
    ) async throws -> LoadedPlan {
        var options = ExplainOptions()
        options.analyze = analyze
        let service = PostgresService()
        // One after the other: the second would take processor time from the
        // query being measured.
        let run = try await service.explain(
            sql: sql, options: options,
            settings: connection.settings, password: connection.password)
        let statistics = await service.pipelineStatistics(
            sql: sql, settings: connection.settings, password: connection.password)
        let query = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        return LoadedPlan(
            document: try ExplainParser.parse(json: run.json, query: query),
            rules: rules,
            statistics: statistics)
    }

    func findings(on nodeID: Int) -> [Diagnostic] {
        findings.filter { $0.nodeID == nodeID || $0.affectedNodeIDs.contains(nodeID) }
    }

    func worstSeverity(on nodeID: Int) -> Severity? {
        findings(on: nodeID).map(\.severity).max()
    }
}
