import Foundation

/// A prose explanation of a plan, generated from the tree and the findings.
///
/// The graph shows *where* time went; this explains *what happened and why*, in
/// the order a person would want to read it: how long it took, what shape the
/// plan is, where the time actually went, and whether the planner was working
/// from good information.
public struct PlanSummary: Sendable, Hashable {
    public struct Stat: Identifiable, Sendable, Hashable {
        public var id: String { label }
        public let label: String
        public let value: String
        /// Secondary context shown under the value, e.g. "of 316 ms".
        public let caption: String?
        public let severity: Severity?
        /// Tooltip explaining what the number means and where it comes from.
        public var explanation: String = ""
    }

    public let headline: String
    public let verdict: String
    public let verdictSeverity: Severity
    public let paragraphs: [String]
    public let stats: [Stat]

    public static func build(
        document: ExplainDocument,
        findings: [Diagnostic]
    ) -> PlanSummary {
        let nodes = document.allNodes
        // A hotspot says where the work is, not that there is too much of it.
        // Every plan has one, so it does not get a say in the verdict.
        let problems = findings.filter { $0.rule != .hotspot }
        let worst = problems.map(\.severity).max() ?? .info

        // MARK: Headline

        let headline: String
        if let wall = document.wallTime {
            headline = "Query completed in \(Fmt.duration(wall))"
        } else {
            headline = "Estimated cost \(Fmt.rows(document.root.metrics.totalCost))"
        }

        // MARK: Verdict

        let actionable = problems.filter { $0.severity >= .moderate }
        let verdict: String
        switch worst {
        case .critical:
            verdict = "This plan has a critical problem — the planner is working from "
                + "badly wrong information."
        case .high:
            verdict = "This plan has serious inefficiencies that are costing real time."
        case .moderate:
            verdict = "This plan works, but there is clear room to improve it."
        case .low:
            verdict = "This plan is broadly healthy, with minor things worth noting."
        case .info:
            verdict = document.hasActuals
                ? "Nothing structurally wrong with this plan."
                : "Estimates only — run with ANALYZE for a real assessment."
        }

        // MARK: Paragraphs

        var paragraphs: [String] = []
        paragraphs.append(shapeParagraph(document: document, nodes: nodes))

        if document.hasActuals, let timing = timingParagraph(document: document) {
            paragraphs.append(timing)
        }
        if let estimation = estimationParagraph(document: document) {
            paragraphs.append(estimation)
        }
        if let memory = memoryParagraph(document: document, findings: findings) {
            paragraphs.append(memory)
        }
        if let io = ioParagraph(document: document) {
            paragraphs.append(io)
        }
        if !actionable.isEmpty {
            paragraphs.append(actionParagraph(actionable))
        }

        // MARK: Stats

        var stats: [Stat] = []
        if let execution = document.executionTime {
            stats.append(Stat(
                label: "Execution",
                value: Fmt.duration(execution),
                caption: document.planningTime.map { "planning \(Fmt.duration($0))" },
                severity: nil,
                explanation: "Wall-clock time the server spent running the query, "
                    + "excluding planning and excluding the time to send results back "
                    + "to the client. This is the 'Execution Time' line of EXPLAIN "
                    + "ANALYZE."))
        }
        if let rows = document.root.metrics.totalActualRows {
            stats.append(Stat(
                label: "Rows returned",
                value: Fmt.rows(rows),
                caption: "\(nodes.count) plan nodes",
                severity: nil,
                explanation: "Rows the top node of the plan emitted -- what the client "
                    + "actually received. Far smaller than the rows read internally "
                    + "whenever the query filters or aggregates."))
        } else {
            stats.append(Stat(
                label: "Plan nodes",
                value: "\(nodes.count)",
                caption: "estimated \(Fmt.rows(document.root.metrics.planRows)) rows",
                severity: nil,
                explanation: "Number of steps in the execution plan. Without ANALYZE "
                    + "only the planner's estimates are available."))
        }

        if let hotspot = document.nodesByExclusiveTime.first, document.totalWork > 0 {
            let share = document.timeShare(of: hotspot)
            stats.append(Stat(
                label: "Hotspot",
                value: hotspot.title,
                caption: "\(Fmt.percent(share)) of plan work",
                severity: document.hotspotSeverity(for: hotspot),
                explanation: "The node that spent the most time on its own work, as "
                    + "opposed to waiting on its children. This is where to look first, "
                    + "though a node can be expensive and still be the right plan."))
        }

        if let worstEstimate = worstMisestimate(in: document) {
            let factor = worstEstimate.metrics.estimationFactor ?? 1
            stats.append(Stat(
                label: "Worst estimate",
                value: Fmt.factor(factor)
                    + (worstEstimate.metrics.estimateWasLow ? " low" : " high"),
                caption: worstEstimate.subject ?? worstEstimate.title,
                // Below the reporting threshold the planner did fine, so the
                // tile is reassurance rather than a warning -- colouring it
                // amber contradicted the paragraph beside it.
                severity: document.estimateSeverity(for: worstEstimate),
                explanation: "The largest gap between predicted and actual row counts "
                    + "anywhere in the plan. Under-estimates are the dangerous "
                    + "direction: they push the planner toward nested loops and "
                    + "undersized hash tables. Nodes cut short by a LIMIT are excluded, "
                    + "since the limit rather than the planner explains those."))
        }

        let buffers = document.totalBuffers
        if !buffers.isEmpty {
            stats.append(Stat(
                label: "Buffers read",
                value: Fmt.blocks(buffers.totalRead),
                caption: buffers.cacheHitRatio.map { "\(Fmt.percent($0)) cache hit" },
                severity: (buffers.cacheHitRatio ?? 1) < 0.5 ? .low : nil,
                explanation: "Table and index data fetched from outside Postgres's "
                    + "shared buffers. A low cache-hit ratio means these timings "
                    + "reflect a cold cache and will improve on a repeat run."))
        }
        if buffers.tempWritten > 0 {
            stats.append(Stat(
                label: "Temp files",
                value: Fmt.blocks(buffers.tempWritten),
                caption: "spilled to disk",
                severity: .moderate,
                explanation: "Scratch data written to disk because it did not fit in "
                    + "work_mem, then read back. Pure overhead -- with enough memory "
                    + "this would be zero."))
        }

        return PlanSummary(
            headline: headline,
            verdict: verdict,
            verdictSeverity: worst,
            paragraphs: paragraphs,
            stats: stats)
    }

    // MARK: - Paragraph builders

    private static func shapeParagraph(
        document: ExplainDocument,
        nodes: [PlanNode]
    ) -> String {
        let relations = Set(nodes.compactMap { $0.kind.isScan ? $0.qualifiedRelation : nil })
        let joins = nodes.filter { $0.kind.isJoin }
        let maxDepth = (nodes.map(\.depth).max() ?? 0) + 1
        let parallel = nodes.contains { ($0.metrics.workersLaunched ?? 0) > 0 }

        var sentence = "The plan has \(nodes.count) node\(nodes.count == 1 ? "" : "s") "
            + "nested \(maxDepth) level\(maxDepth == 1 ? "" : "s") deep"

        if relations.isEmpty {
            sentence += "."
        } else {
            let names = relations.sorted().joined(separator: ", ")
            sentence += ", reading \(relations.count) relation"
                + "\(relations.count == 1 ? "" : "s") (\(names))."
        }

        if !joins.isEmpty {
            let kinds = Dictionary(grouping: joins, by: \.nodeType)
                .map { "\($0.value.count) \($0.key.lowercased())" }
                .sorted()
                .joined(separator: " and ")
            sentence += " It joins them with \(kinds)."
        }
        if parallel {
            let workers = nodes.compactMap(\.metrics.workersLaunched).max() ?? 0
            sentence += " Execution was parallelised across \(workers) worker"
                + "\(workers == 1 ? "" : "s") plus the leader."
        }
        return sentence
    }

    private static func timingParagraph(document: ExplainDocument) -> String? {
        let ranked = document.nodesByExclusiveTime.filter {
            document.timeShare(of: $0) >= 0.05
        }
        guard let top = ranked.first, let total = document.totalTime, total > 0 else {
            return nil
        }

        let topShare = document.timeShare(of: top)
        // Under parallelism, summed worker time exceeds wall time, so shares
        // are of total work rather than of the clock. Say which.
        let basis = document.usedParallelWorkers ? "the plan's total work" : "execution time"
        var sentence: String

        if topShare >= 0.5 {
            sentence = "Work is dominated by a single node: \(nodeLabel(top)) accounts for "
                + "\(Fmt.percent(topShare)) of \(basis) "
                + "(\(Fmt.duration(top.metrics.exclusiveTime)) of its own work, against "
                + "\(Fmt.duration(total)) on the clock)."
        } else {
            sentence = "The heaviest node is \(nodeLabel(top)) at \(Fmt.percent(topShare)) "
                + "of \(basis) (\(Fmt.duration(top.metrics.exclusiveTime)))."
        }

        let others = ranked.dropFirst().prefix(2)
        if !others.isEmpty {
            let list = others
                .map { "\(nodeLabel($0)) at \(Fmt.percent(document.timeShare(of: $0)))" }
                .joined(separator: ", and ")
            sentence += " It is followed by \(list)."
        }

        if ranked.count == 1 && topShare < 0.5 {
            sentence += " The remaining time is spread thinly across the rest of the plan, "
                + "so there is no single node to target."
        }
        return sentence
    }

    private static func estimationParagraph(document: ExplainDocument) -> String? {
        // With the rule off there is nothing to go by, and so nothing to vouch for.
        guard document.hasActuals, !document.rules.isOff(.rowMisestimate) else { return nil }
        guard let worst = worstMisestimate(in: document),
              let factor = worst.metrics.estimationFactor,
              factor >= document.rules[.misestimateFactor] else {
            return "The planner's row estimates track reality closely throughout, so its "
                + "choice of join and scan strategies was made on good information."
        }

        let direction = worst.metrics.estimateWasLow ? "far fewer" : "far more"
        var sentence = "Row estimates are unreliable here. \(nodeLabel(worst)) was expected "
            + "to produce \(Fmt.rows(worst.metrics.planRows)) rows but produced "
            + "\(Fmt.rows(worst.metrics.actualRows)) — \(Fmt.factor(factor)) "
            + "\(worst.metrics.estimateWasLow ? "more" : "fewer") than predicted."

        if worst.metrics.estimateWasLow {
            sentence += " Because the planner expected \(direction) rows, every decision "
                + "above this node — join order, join strategy, memory sizing — was made "
                + "on a false premise."
        }

        let badCount = document.allNodes
            .filter { document.estimateSeverity(for: $0) != nil }.count
        if badCount > 1 {
            let least = Fmt.factor(document.rules[.misestimateFactor])
            sentence += " \(badCount) nodes are off by \(least) or more."
        }
        return sentence
    }

    private static func memoryParagraph(
        document: ExplainDocument,
        findings: [Diagnostic]
    ) -> String? {
        let spills = findings.filter { $0.rule == .diskSort || $0.rule == .hashSpill }
        guard !spills.isEmpty else { return nil }

        let temp = document.totalBuffers.tempWritten
        var sentence = "Parts of this query did not fit in memory. "
        sentence += spills
            .map { $0.title.prefix(1).lowercased() + $0.title.dropFirst() }
            .joined(separator: "; ")
        sentence += "."
        if temp > 0 {
            sentence += " In total \(Fmt.blocks(temp)) of temporary files were "
                + "written and read back, which is disk I/O the query would not do at all "
                + "with enough work_mem."
        }
        return sentence
    }

    private static func ioParagraph(document: ExplainDocument) -> String? {
        let buffers = document.totalBuffers
        guard buffers.totalRead > 0 else { return nil }
        guard let ratio = buffers.cacheHitRatio else { return nil }

        // A cold cache on a small read is not worth a paragraph.
        guard buffers.totalRead >= 1_000 || ratio < 0.5 else { return nil }

        var sentence = "The query touched \(Fmt.blocks(buffers.sharedHit + buffers.sharedRead)) "
            + "of table and index data, \(Fmt.percent(ratio)) of it already in shared buffers."
        if ratio < 0.5 {
            sentence += " More than half came from outside the cache, so these timings "
                + "reflect a cold cache and will improve on a repeat run."
        }
        return sentence
    }

    private static func actionParagraph(_ findings: [Diagnostic]) -> String {
        // By value, as the heading promises: severity says how bad a finding is,
        // share says how much of the query it is about. The sort is stable, so
        // severity still settles ties.
        let recommendations = findings.enumerated()
            .sorted {
                $0.element.share != $1.element.share
                    ? $0.element.share > $1.element.share
                    : $0.offset < $1.offset
            }
            .compactMap(\.element.recommendation)
            .reduce(into: [String]()) { unique, item in
                // Several nodes often produce the same advice; say it once.
                if !unique.contains(item) { unique.append(item) }
            }
            .prefix(3)

        guard !recommendations.isEmpty else {
            // Counts only the actionable subset, so say so -- the Findings tab
            // shows every finding and the two numbers otherwise look wrong.
            return findings.count == 1
                ? "One finding is worth acting on; see the Findings tab."
                : "\(findings.count) findings are worth acting on; "
                    + "see the Findings tab."
        }
        return "Highest-value changes: " + recommendations
            .enumerated()
            .map { "(\($0.offset + 1)) \($0.element)" }
            .joined(separator: " ")
    }

    // MARK: - Helpers

    /// The worst estimation error the planner is actually responsible for.
    private static func worstMisestimate(in document: ExplainDocument) -> PlanNode? {
        document.allNodes
            .filter { node in
                document.estimateErrorIsGenuine(node)
                    && max(node.metrics.actualRows ?? 0, node.metrics.planRows)
                        >= document.rules[.misestimateRows]
            }
            .max { ($0.metrics.estimationFactor ?? 0) < ($1.metrics.estimationFactor ?? 0) }
    }

    /// Uses `title` rather than `nodeType` so a parallel-aware node reads as
    /// "Parallel Hash Join", which is how it is labelled on the canvas.
    private static func nodeLabel(_ node: PlanNode) -> String {
        if let subject = node.subject {
            return "\(node.title) on \(subject)"
        }
        return node.title
    }
}
