import Foundation

/// Rules about scans that read a table to find a few of its rows, and about
/// functions, which the planner can only guess at.
extension DiagnosticEngine {

    static func scanFindings(_ node: PlanNode, in document: ExplainDocument) -> [Diagnostic] {
        guard node.kind == .seqScan else { return [] }
        let (examined, removed) = readAndRemoved(node)
        let isLarge = examined >= document.rules[.seqScanRows]
            && removed / examined >= document.rules[.seqScanDiscarded]
        // Whether or not the rule for large ones is on: turned off, it should not
        // come back under another name.
        let finding = isLarge
            ? sequentialScan(node, in: document) : growingScan(node, in: document)
        return finding.map { [$0] } ?? []
    }

    /// Rows a scan read and rows it threw away, in all its runs. A scan of 9k rows
    /// run 200 times on the inner side of a join read 1.8M rows, not 9k.
    private static func readAndRemoved(_ node: PlanNode) -> (examined: Double, removed: Double) {
        let returned = node.metrics.totalActualRows ?? node.metrics.planRows
        let removed = node.metrics.acrossLoops(node.metrics.rowsRemovedByFilter) ?? 0
        return (returned + removed, removed)
    }

    private static func sequentialScan(
        _ node: PlanNode, in document: ExplainDocument
    ) -> Diagnostic {
        let metrics = node.metrics
        let (examined, removed) = readAndRemoved(node)
        // Say why more rows were read than the table holds. Not for a
        // parallel-aware scan: that shares one pass between processes.
        let times: String
        if !document.loopsCountProcesses(node), metrics.actualLoops > 1 {
            times = ", over \(Fmt.rows(metrics.actualLoops)) runs"
        } else if !node.parallelAware, metrics.actualLoops > 1 {
            times = ", because each of \(Fmt.rows(metrics.actualLoops)) "
                + "processes scanned the whole table"
        } else {
            times = ""
        }
        return Diagnostic(
            rule: .sequentialScan,
            severity: examined >= 500_000 ? .high : .moderate,
            title: "Sequential scan on \(node.qualifiedRelation ?? "table") "
                + "discards \(Fmt.percent(removed / examined)) of rows",
            detail: "Read \(Fmt.rows(examined)) rows and returned "
                + "\(Fmt.rows(examined - removed))\(times).\(filterNote(node))",
            recommendation: "An index on the filtered column(s) would let Postgres "
                + "skip the rows it is currently reading and throwing away.",
            suggestedIndex: IndexAdvice.candidate(for: node, in: document),
            nodeID: node.id,
            metric: Fmt.rows(examined))
    }

    /// A scan that costs nothing yet. Its time and size say all is well, and only
    /// how much of the table it throws away says that it will not stay so.
    private static func growingScan(
        _ node: PlanNode, in document: ExplainDocument
    ) -> Diagnostic? {
        guard node.metrics.wasExecuted else { return nil }
        let (examined, removed) = readAndRemoved(node)
        let runs = document.loopsCountProcesses(node) ? 1 : max(1, node.metrics.actualLoops)
        guard examined / runs >= document.rules[.growingScanRows],
              removed / examined >= document.rules[.growingScanDiscarded]
        else { return nil }
        return Diagnostic(
            rule: .growingScan,
            severity: .low,
            title: "Sequential scan on \(node.qualifiedRelation ?? "table") reads "
                + "\(Fmt.rows(examined)) rows to return \(Fmt.rows(examined - removed))",
            detail: "It is quick while the table is small. It reads all of it to find a few "
                + "rows, though, so it takes longer with every row added.\(filterNote(node))",
            recommendation: "An index on the filtered column(s) would keep it quick.",
            suggestedIndex: IndexAdvice.candidate(for: node, in: document),
            nodeID: node.id,
            metric: Fmt.rows(examined))
    }

    private static func filterNote(_ node: PlanNode) -> String {
        node.raw["Filter"]?.stringValue.map { " Filter: \($0)" } ?? ""
    }

    /// The function an estimate comes from, when no table has a part in it.
    static func guessingFunction(below node: PlanNode) -> PlanNode? {
        let below = node.flattened
        guard below.allSatisfy({ $0.relationName == nil }) else { return nil }
        return below.first { $0.kind == .functionScan }
    }

    /// Its rows come from no table, so ANALYZE has nothing to learn them from.
    static func functionAdvice(_ node: PlanNode) -> String {
        let advice = "The planner does not look inside a function. It goes by the ROWS the "
            + "function declares, 1,000 unless it says otherwise, so ANALYZE cannot help."
        // One that comes with Postgres is not anybody's to alter.
        guard let function = node.functionName, node.schemaName != "pg_catalog" else {
            return advice
        }
        var name = IndexAdvice.quoted(function)
        if let schema = node.schemaName, schema != "public" {
            name = "\(IndexAdvice.quoted(schema)).\(name)"
        }
        let rows = String(format: "%.0f", max(node.metrics.actualRows ?? 1, 1))
        return "\(advice) Declare what is usual: ALTER FUNCTION \(name) ROWS \(rows);"
    }
}
