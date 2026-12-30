import Foundation

/// What came of one query, among many: a short report, to see what to look at
/// first and what changed since the last time.
///
/// Plain data. It is written as JSON for other programs, and read back to be
/// compared with a later run.
public struct QueryReport: Sendable, Hashable {
    public var name: String
    public var query: String?
    /// Why there is no plan. The rest is then empty.
    public var error: String?
    public var planningMs: Double?
    public var executionMs: Double?
    /// Pages touched, in the cache or not, and temporary ones. Unlike time it
    /// hardly changes from one run to the next. Nil when the plan does not say.
    public var pages: Double?
    /// Those of them that were not in the cache.
    public var pagesRead: Double?
    public var rows: Double?
    /// How often a statement inside a function ran. The figures are for all of
    /// them.
    public var calls = 1.0
    public var findings: [FindingReport] = []
    /// The statements that functions ran on the query's behalf.
    public var nested: [QueryReport] = []

    init(name: String) { self.name = name }

    public init(name: String, document: ExplainDocument, findings: [Diagnostic]) {
        self.name = name
        query = document.queryText
        planningMs = document.planningTime
        executionMs = document.totalTime
        rows = document.root.metrics.totalActualRows
        if document.hasActuals, document.root.raw["Shared Hit Blocks"] != nil {
            pages = Double(document.root.metrics.buffers.pages)
            pagesRead = Double(document.root.metrics.buffers.totalRead)
        }
        self.findings = findings.map { FindingReport($0, in: document) }
    }

    public static func failed(name: String, query: String?, error: String) -> QueryReport {
        var report = QueryReport(name: name)
        report.query = query
        report.error = error
        return report
    }

    /// The worst that was found, here or in a statement inside a function. A
    /// hotspot has no say: every plan has one.
    public var severity: Severity? {
        (problems.map(\.severity) + nested.compactMap(\.severity)).max()
    }

    public var problems: [FindingReport] { findings.filter(\.isProblem) }

    /// Whether anything is at least this bad.
    public func reaches(_ threshold: Severity) -> Bool {
        severity.map { $0 >= threshold } ?? false
    }

    // MARK: - Order

    /// What a list of reports goes by, the most of it first.
    public enum Order: String, Sendable, CaseIterable {
        /// The worst finding, then pages, then time.
        case severity
        case pages
        case time
    }

    /// Queries that failed come last: there is nothing to rank them by.
    public static func ranked(_ reports: [QueryReport], by order: Order) -> [QueryReport] {
        func rank(_ report: QueryReport) -> [Double] {
            let severity = Double(report.severity?.rawValue ?? -1)
            let (pages, time) = (report.pages ?? -1, report.executionMs ?? -1)
            let isGood = report.error == nil ? 1.0 : 0
            switch order {
            case .severity: return [isGood, severity, pages, time]
            case .pages:    return [isGood, pages, time, severity]
            case .time:     return [isGood, time, pages, severity]
            }
        }
        return reports.enumerated().map { ($0.offset, rank($0.element), $0.element) }
            .sorted { a, b in
                a.1 == b.1 ? a.0 < b.0 : b.1.lexicographicallyPrecedes(a.1)
            }
            .map(\.2)
    }

    // MARK: - Inside functions

    /// Reports on the statements that functions ran, from the messages
    /// `auto_explain` sent about them. One for each different statement, the one
    /// that took longest altogether first; its findings are those of its slowest
    /// run.
    public static func nested(in messages: [String], rules: RuleSettings) -> [QueryReport] {
        var found: [(slowest: Double, report: QueryReport)] = []
        for message in messages where message.hasPrefix("duration: ") {
            guard let start = message.firstIndex(of: "{"),
                  var document = try? ExplainParser.parse(json: String(message[start...]))
            else { continue }
            let query = document.queryText ?? ""
            // The statement being explained is reported too, and is the main plan.
            if query.hasPrefix("EXPLAIN (") || query.hasPrefix("PREPARE loblolly_") { continue }
            document.rules = rules
            let report = QueryReport(
                name: oneLine(query), document: document,
                findings: DiagnosticEngine.analyze(document))
            let time = report.executionMs ?? 0
            guard let index = found.firstIndex(where: { $0.report.query == report.query }) else {
                found.append((time, report))
                continue
            }
            func add(_ path: WritableKeyPath<QueryReport, Double?>) {
                guard let more = report[keyPath: path] else { return }
                found[index].report[keyPath: path] = (found[index].report[keyPath: path] ?? 0) + more
            }
            found[index].report.calls += 1
            add(\.executionMs)
            add(\.pages)
            add(\.pagesRead)
            add(\.rows)
            if time > found[index].slowest {
                found[index].slowest = time
                found[index].report.findings = report.findings
            }
        }
        return ranked(found.map(\.report), by: .time)
    }

    /// The start of a statement, to know it by.
    private static func oneLine(_ sql: String) -> String {
        let text = sql.unicodeScalars.split { " \t\r\n".unicodeScalars.contains($0) }
            .map(String.init).joined(separator: " ").unicodeScalars
        return text.count <= 80 ? String(text) : String(text.prefix(79)) + "…"
    }
}

extension BufferUsage {
    /// Everything touched: found in the cache, read, and temporary.
    var pages: Int { sharedHit + localHit + totalRead + totalTemp }
}
