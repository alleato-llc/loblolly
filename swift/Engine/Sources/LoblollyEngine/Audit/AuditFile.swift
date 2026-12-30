import Foundation

/// The JSON report. Its format is in `docs/ARCHITECTURE.md`.
public enum AuditFile {
    /// Raised when a program that reads the report would have to change.
    private static let version = 1.0

    // MARK: - Writing

    public static func json(
        _ reports: [QueryReport], comparison: AuditComparison? = nil
    ) -> String {
        var fields: [(String, AuditJSON)] = [
            ("loblolly", .number(version)),
            ("queries", .list(reports.map(query))),
        ]
        if let comparison { fields.append(("comparison", compared(comparison))) }
        return AuditJSON.object(fields).text
    }

    public static func json(foreignKeys: [ForeignKey]) -> String {
        AuditJSON.object([
            ("loblolly", .number(version)),
            ("unindexedForeignKeys", .list(foreignKeys.map { key in
                .object([
                    ("name", .text(key.name)),
                    ("table", .text(key.table)),
                    ("columns", .list(key.columns.map(AuditJSON.text))),
                    ("references", .text(key.references)),
                    ("rows", AuditJSON(key.rows)),
                    ("index", .text(key.index)),
                ])
            })),
        ]).text
    }

    private static func query(_ report: QueryReport) -> AuditJSON {
        .object([
            ("name", .text(report.name)),
            ("query", AuditJSON(report.query)),
            ("error", AuditJSON(report.error)),
            ("severity", AuditJSON(report.severity?.name)),
            ("planningMs", AuditJSON(report.planningMs)),
            ("executionMs", AuditJSON(report.executionMs)),
            ("pages", AuditJSON(report.pages)),
            ("pagesRead", AuditJSON(report.pagesRead)),
            ("rows", AuditJSON(report.rows)),
            ("calls", .number(report.calls)),
            ("findings", findings(report.findings)),
            ("nested", .list(report.nested.map(query))),
        ])
    }

    private static func findings(_ findings: [FindingReport]) -> AuditJSON {
        .list(findings.map { finding in
            .object([
                ("rule", .text(finding.rule)),
                ("severity", .text(finding.severity.name)),
                ("title", .text(finding.title)),
                ("detail", .text(finding.detail)),
                ("recommendation", AuditJSON(finding.recommendation)),
                ("index", AuditJSON(finding.index)),
                ("nodeId", AuditJSON(finding.nodeID)),
                ("node", AuditJSON(finding.node)),
                ("table", AuditJSON(finding.table)),
                ("numbers", .object(finding.numbers.map { ($0.name, .number($0.value)) })),
            ])
        })
    }

    private static func compared(_ comparison: AuditComparison) -> AuditJSON {
        func sides(_ before: Double?, _ after: Double?) -> AuditJSON {
            .object([("before", AuditJSON(before)), ("after", AuditJSON(after))])
        }
        return .object([
            ("queries", .list(comparison.pairs.map { pair in
                .object([
                    ("name", .text(pair.after.name)),
                    ("pages", sides(pair.before.pages, pair.after.pages)),
                    ("executionMs", sides(pair.before.executionMs, pair.after.executionMs)),
                    ("fixed", findings(pair.fixed)),
                    ("added", findings(pair.added)),
                ])
            })),
            ("onlyBefore", .list(comparison.gone.map(AuditJSON.text))),
            ("onlyAfter", .list(comparison.new.map(AuditJSON.text))),
        ])
    }

    // MARK: - Reading

    /// Whether a text is one of these reports, and not a plan.
    public static func isAudit(_ text: String) -> Bool { file(in: text) != nil }

    public static func read(_ text: String) throws -> [QueryReport] {
        guard let file = file(in: text) else {
            throw AuditFileError("It is not a report written with --json.")
        }
        guard file["loblolly"]?.doubleValue == version else {
            throw AuditFileError("It was written by a version of loblolly with another format.")
        }
        guard file["queries"] != nil else { throw AuditFileError("It has no queries in it.") }
        return queries(file["queries"])
    }

    private static func file(in text: String) -> [String: JSONValue]? {
        let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        guard let file = parsed?.objectValue, file["loblolly"] != nil else { return nil }
        return file
    }

    private static func queries(_ value: JSONValue?) -> [QueryReport] {
        (value?.arrayValue ?? []).compactMap(\.objectValue).map { query in
            var report = QueryReport(name: query["name"]?.stringValue ?? "")
            report.query = query["query"]?.stringValue
            report.error = query["error"]?.stringValue
            report.planningMs = query["planningMs"]?.doubleValue
            report.executionMs = query["executionMs"]?.doubleValue
            report.pages = query["pages"]?.doubleValue
            report.pagesRead = query["pagesRead"]?.doubleValue
            report.rows = query["rows"]?.doubleValue
            report.calls = query["calls"]?.doubleValue ?? 1
            report.findings = (query["findings"]?.arrayValue ?? [])
                .compactMap(\.objectValue).map(FindingReport.init)
            report.nested = queries(query["nested"])
            return report
        }
    }
}

public struct AuditFileError: LocalizedError, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
