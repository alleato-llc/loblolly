import Foundation

/// One finding in a `QueryReport`.
public struct FindingReport: Sendable, Hashable {
    /// What was measured.
    public struct Number: Sendable, Hashable {
        public let name: String
        public let value: Double
    }

    public let rule: String
    public let severity: Severity
    public let title: String
    public let detail: String
    public let recommendation: String?
    public let index: String?
    public let nodeID: Double?
    public let node: String?
    public let table: String?
    public let numbers: [Number]

    /// Whether it is about something wrong, and not only about where the work is.
    public var isProblem: Bool { rule != RuleID.hotspot.rawValue }

    init(_ finding: Diagnostic, in document: ExplainDocument) {
        let node = finding.nodeID.flatMap(document.root.node(withID:))
        rule = finding.rule.rawValue
        severity = finding.severity
        title = finding.title
        detail = finding.detail
        recommendation = finding.recommendation
        index = finding.suggestedIndex
        nodeID = node.map { Double($0.id) }
        self.node = node?.title
        table = node?.qualifiedRelation
        numbers = Self.numbers(behind: finding, at: node, in: document)
    }

    /// Reads one back.
    init(_ object: [String: JSONValue]) {
        rule = object["rule"]?.stringValue ?? ""
        severity = object["severity"]?.stringValue.flatMap(Severity.init(name:)) ?? .info
        title = object["title"]?.stringValue ?? ""
        detail = object["detail"]?.stringValue ?? ""
        recommendation = object["recommendation"]?.stringValue
        index = object["index"]?.stringValue
        nodeID = object["nodeId"]?.doubleValue
        node = object["node"]?.stringValue
        table = object["table"]?.stringValue
        let numbers = object["numbers"]?.objectValue ?? [:]
        self.numbers = Self.names.compactMap { name in
            numbers[name]?.doubleValue.map { Number(name: name, value: $0) }
        }
    }

    /// In the order they are written in, which reading them into a dictionary
    /// loses.
    private static let names = [
        "share", "selfMs", "pages", "planRows", "actualRows", "loops", "totalRows",
        "totalRowsRemoved", "estimateFactor", "planningMs", "executionMs", "triggerMs", "jitMs",
    ]

    /// The figures behind a finding. Rows are for one loop where a plan has them
    /// so, and totals where the name says that they are.
    private static func numbers(
        behind finding: Diagnostic, at node: PlanNode?, in document: ExplainDocument
    ) -> [Number] {
        var numbers: [(String, Double?)] = [("share", finding.share)]
        if let node {
            let metrics = node.metrics
            let removed = [
                metrics.rowsRemovedByFilter, metrics.rowsRemovedByJoinFilter,
                metrics.rowsRemovedByIndexRecheck,
            ].compactMap { $0 }
            let hasBuffers = node.raw["Shared Hit Blocks"] != nil
            numbers += [
                ("selfMs", metrics.exclusiveTime),
                ("pages", hasBuffers ? Double(metrics.exclusiveBuffers.pages) : nil),
                ("planRows", metrics.planRows),
                ("actualRows", metrics.actualRows),
                ("loops", metrics.actualLoops),
                ("totalRows", metrics.totalActualRows),
                ("totalRowsRemoved",
                 metrics.acrossLoops(removed.isEmpty ? nil : removed.reduce(0, +))),
                ("estimateFactor", metrics.estimationFactor),
            ]
        } else {
            let jit = document.jit.map { $0["Timing"]?.objectValue?["Total"]?.doubleValue ?? 0 }
            numbers += [
                ("planningMs", document.planningTime),
                ("executionMs", document.executionTime),
                ("triggerMs", finding.rule == .triggerOverhead
                    ? document.triggers.reduce(0) { $0 + $1.time } : nil),
                ("jitMs", finding.rule == .jitOverhead ? jit : nil),
            ]
        }
        return numbers.compactMap { name, value in value.map { Number(name: name, value: $0) } }
    }
}
