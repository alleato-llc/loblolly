import Foundation

/// Turns a parsed plan into a ranked list of findings.
///
/// Every rule is independent and reads only from precomputed `NodeMetrics`, so
/// adding one is a local change. Rules deliberately stay quiet on small
/// numbers: a plan with nothing wrong should produce an empty list, not a wall
/// of technically-true trivia.
public enum DiagnosticEngine {

    public static func analyze(_ document: ExplainDocument) -> [Diagnostic] {
        var findings: [Diagnostic] = []

        if !document.hasActuals {
            findings.append(Diagnostic(
                rule: .noAnalyze,
                severity: .info,
                title: "Plan was not run with ANALYZE",
                detail: """
                    Everything shown is the planner's estimate. Row counts, \
                    timings and buffer usage are unavailable, so estimation \
                    errors and spills cannot be detected.
                    """,
                recommendation: "Re-run with EXPLAIN (ANALYZE, BUFFERS) to execute "
                    + "the query and capture real measurements.",
                nodeID: nil,
                metric: nil))
        }

        for node in document.allNodes {
            let found = workFindings(node, in: document) + resourceFindings(node, in: document)
            findings.append(contentsOf: found.map { finding in
                var finding = finding
                finding.share = stake(of: finding.rule, at: node, in: document)
                finding.affectedNodeIDs = [node.id]
                return finding
            })
        }
        findings.append(contentsOf: planFindings(document))
        findings.removeAll { document.rules.isOff($0.rule) }

        return ranked(groupingPartitions(findings, in: document))
    }

    /// How much of the plan's work a finding on `node` is about.
    ///
    /// Usually the node's own. Two rules describe a cost that lands elsewhere:
    /// a nested loop's is in the inner side it repeats, and a hash that spills
    /// makes the join above it write and re-read the other input.
    private static func stake(
        of rule: RuleID,
        at node: PlanNode,
        in document: ExplainDocument
    ) -> Double {
        switch rule {
        case .nestedLoopBlowup:
            return node.innerChild.map(document.subtreeShare(of:)) ?? 0
        case .hashSpill:
            let join = document.allNodes.first { parent in
                parent.kind == .hashJoin && parent.children.contains { $0.id == node.id }
            }
            return document.timeShare(of: node) + (join.map(document.timeShare(of:)) ?? 0)
        default:
            return document.timeShare(of: node)
        }
    }

    // MARK: - Whole-plan rules

    private static func planFindings(_ document: ExplainDocument) -> [Diagnostic] {
        var findings: [Diagnostic] = []

        if let planning = document.planningTime,
           let execution = document.executionTime,
           planning > execution, planning > document.rules[.planningTime],
           execution >= document.rules[.planningExecution] {
            findings.append(Diagnostic(
                rule: .planningDominates,
                severity: .moderate,
                title: "Planning took longer than execution",
                detail: """
                    Planning \(Fmt.duration(planning)) versus execution \
                    \(Fmt.duration(execution)). For a query run often, the planner is now \
                    the bottleneck.
                    """,
                recommendation: "Consider a prepared statement so the plan is reused, or "
                    + "simplify the query -- planning cost grows quickly with the number of "
                    + "joined relations.",
                nodeID: nil,
                metric: Fmt.duration(planning),
                // Longer than the whole execution, by definition.
                share: 1))
        }

        guard let execution = document.executionTime, execution > 0,
              execution >= document.rules.shortQuery
        else { return findings }

        if !document.triggers.isEmpty {
            let triggerTime = document.triggers.reduce(0) { $0 + $1.time }
            let share = triggerTime / execution
            if share >= document.rules[.triggerShare] {
                let worst = document.triggers.first { trigger in
                    document.triggers.allSatisfy { $0.time <= trigger.time }
                }
                let unindexed = document.unindexedForeignKeys.first {
                    $0.name == worst?.constraint
                }
                findings.append(Diagnostic(
                    rule: .triggerOverhead,
                    severity: share >= 0.4 ? .moderate : .low,
                    title: "Triggers account for \(Fmt.percent(share)) of runtime",
                    detail: """
                        \(Fmt.duration(triggerTime)) across \(document.triggers.count) \
                        trigger(s). Slowest: \(worst?.constraint ?? worst?.name ?? "unknown") at \
                        \(Fmt.duration(worst?.time)).
                        """,
                    recommendation: "Trigger time is invisible in the plan tree. "
                        + (unindexed.map { key in
                            "Foreign key \(key.name) has no index on \(key.table), so that "
                                + "table is read in full for every row the key is checked for."
                        } ?? "Check foreign keys without indexes on the referencing side."),
                    suggestedIndex: unindexed?.index,
                    nodeID: nil,
                    metric: Fmt.duration(triggerTime),
                    share: min(share, 1)))
            }
        }

        if let jit = document.jit {
            let jitTime = jit["Timing"]?.objectValue?["Total"]?.doubleValue ?? 0
            let share = jitTime / execution
            if share >= document.rules[.jitShare] {
                findings.append(Diagnostic(
                    rule: .jitOverhead,
                    severity: .moderate,
                    title: "JIT compilation is \(Fmt.percent(share)) of runtime",
                    detail: """
                        \(Fmt.duration(jitTime)) spent compiling \
                        \(jit["Functions"]?.intValue ?? 0) functions. JIT pays off on long \
                        queries; on short ones it is pure overhead.
                        """,
                    recommendation: "Raise jit_above_cost, or SET jit = off for this query.",
                    nodeID: nil,
                    metric: Fmt.duration(jitTime),
                    share: min(share, 1)))
            }
        }

        return findings
    }

    // MARK: - Helpers

    /// A short human name for a node, used in finding titles.
    ///
    /// Uses `title`, not `nodeType`, so this matches the card on the canvas and
    /// the inspector header exactly. A plan can contain both a "Hash Join" and
    /// a "Parallel Hash Join"; naming a finding after the bare node type points
    /// the reader at the wrong one.
    static func describe(_ node: PlanNode) -> String {
        if let subject = node.subject {
            return "\(node.title) on \(subject)"
        }
        return node.title
    }
}
