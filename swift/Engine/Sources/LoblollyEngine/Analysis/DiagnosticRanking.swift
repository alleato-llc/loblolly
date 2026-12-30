import Foundation

/// Orders findings, and folds the ones that repeat across partitions.
extension DiagnosticEngine {

    /// Worst first, then by how much of the plan's work is at stake, then by
    /// position so the list is stable.
    static func ranked(_ findings: [Diagnostic]) -> [Diagnostic] {
        findings.sorted {
            if $0.severity != $1.severity { return $0.severity > $1.severity }
            if $0.share != $1.share { return $0.share > $1.share }
            return ($0.nodeID ?? -1) < ($1.nodeID ?? -1)
        }
    }

    /// Reports a finding once per partitioned table rather than once per
    /// partition.
    ///
    /// Partitions share their columns, their indexes and usually their problem,
    /// so forty identical findings are one finding with a count -- and forty of
    /// them bury whatever else is wrong with the plan.
    static func groupingPartitions(
        _ findings: [Diagnostic],
        in document: ExplainDocument
    ) -> [Diagnostic] {
        var tables: [Int: String] = [:]
        assignPartitionedTables(document.root, append: nil, into: &tables)

        var order: [String] = []
        var groups: [String: [Diagnostic]] = [:]
        for finding in findings {
            let key = finding.nodeID.flatMap { tables[$0] }
                .map { "\(finding.rule.rawValue)/\($0)" } ?? finding.id
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(finding)
        }

        return order.compactMap { key in
            guard let group = groups[key], let worst = ranked(group).first else { return nil }
            guard group.count > 1 else { return worst }
            let others = group.count - 1
            var merged = Diagnostic(
                rule: worst.rule,
                severity: worst.severity,
                title: "\(worst.title) (and \(others) more partition\(others == 1 ? "" : "s"))",
                detail: worst.detail + " The same was found on \(group.count) partitions of "
                    + "this table; the figures are for the worst of them.",
                recommendation: worst.recommendation,
                // It would name one partition, and the index belongs on the table.
                suggestedIndex: nil,
                nodeID: worst.nodeID,
                metric: worst.metric)
            merged.share = min(1, group.reduce(0) { $0 + $1.share })
            merged.affectedNodeIDs = group.compactMap(\.nodeID)
            return merged
        }
    }

    /// Maps each partition scan to a key for the table it belongs to.
    ///
    /// Postgres numbers the aliases of an Append's partitions, so `events e`
    /// becomes `e_1`, `e_2` and so on. A `UNION ALL` also produces an Append,
    /// and its branches keep their own aliases and so do not match.
    private static func assignPartitionedTables(
        _ node: PlanNode,
        append: Int?,
        into tables: inout [Int: String]
    ) {
        if let append, let base = node.partitionAliasBase {
            for member in node.flattened where member.alias == nil || member.id == node.id {
                tables[member.id] = "\(append)/\(base)/\(member.nodeType)"
            }
        }
        let isAppend = node.kind == .append || node.kind == .mergeAppend
        for child in node.children {
            assignPartitionedTables(child, append: isAppend ? node.id : append, into: &tables)
        }
    }
}
