import Foundation
import LoblollyEngine

/// A plan as text: what `EXPLAIN` says, with the parts that decide something
/// first and the parts that do not left out.
struct TextReport {
    let plan: LoadedPlan
    let width: Int
    let color: Bool

    private enum Ink: String {
        case plain = "", heading = "1", faint = "2"
        case good = "32", mild = "36", warning = "33", bad = "31", worst = "1;31"
    }

    func text(sections: [Invocation.Section]) -> String {
        let text = sections.map { section in
            switch section {
            case .summary:  return summary
            case .pipeline: return pipeline
            case .plan:     return tree
            case .stages:   return stages
            case .findings: return findings
            }
        }
        .map { $0.joined(separator: "\n") }
        .joined(separator: "\n\n")
        guard let note = plan.document.rules.note else { return text }
        return text + "\n\n" + wrapped(note, ink: .faint).joined(separator: "\n")
    }

    // MARK: - Sections

    private var summary: [String] {
        [ink(plan.summary.headline, .heading)]
            + wrapped(plan.summary.verdict, ink: ink(for: plan.summary.verdictSeverity))
    }

    private var pipeline: [String] {
        let steps = plan.pipeline.entries.map { entry in
            entry.step.rawValue + " " + StepText.time(entry, in: plan.document)
        }
        return [heading("PIPELINE")]
            + wrapped(steps.joined(separator: " → "))
            + (plan.pipeline.note.map { wrapped($0, ink: .faint) } ?? [])
    }

    private var tree: [String] {
        let document = plan.document
        let rows = PlanBreakdown.rows(for: document, order: .planOrder)
        let prefixes = PlainText.treePrefixes(depths: rows.map(\.depth))
        let measured = document.hasActuals

        var lines = [
            heading("PLAN"),
            ink((measured ? " work      time    rows  " : " cost    rows  ") + "node", .faint),
        ]
        for (row, prefix) in zip(rows, prefixes) {
            guard let node = document.root.node(withID: row.nodeID) else { continue }
            let share = PlainText.right(Fmt.share(row.share), 5)
            let count = PlainText.right(
                Fmt.rows(measured ? node.metrics.totalActualRows : node.metrics.planRows), 6)
            let figures = measured
                ? "\(share)  \(PlainText.right(Fmt.duration(row.selfTime), 8))  \(count)  "
                : "\(share)  \(count)  "

            var line = ink(figures, row.isTrivial ? .faint : .plain) + ink(prefix, .faint)
                + ink(row.title, row.isTrivial ? .plain : .heading)
            if let subject = row.subject { line += " " + ink(subject, .mild) }
            if !node.metrics.wasExecuted { line += ink("  never ran", .faint) }
            if let severity = document.estimateSeverity(for: node),
               let factor = node.metrics.estimationFactor {
                line += ink(
                    "  estimate \(Fmt.factor(factor)) too \(node.metrics.estimateWasLow ? "low" : "high")",
                    ink(for: severity))
            }
            lines.append(line)
        }
        return lines
    }

    private var stages: [String] {
        let digits = String(plan.stages.count).count
        let indent = digits + 2
        var lines = [heading("STAGES")]
        for stage in plan.stages {
            let number = PlainText.right("\(stage.number)", digits)
            lines.append(
                "\(number)  \(ink(stage.title, .heading))  \(ink(StageText.figures(stage), .plain))")
            lines += wrapped(
                StageText.members(stage, in: plan.document), ink: .faint, indent: indent)
        }
        return lines
    }

    private var findings: [String] {
        guard !plan.findings.isEmpty else { return [heading("FINDINGS"), "None."] }
        return [heading("FINDINGS")] + plan.findings.flatMap { finding -> [String] in
            var lines = [
                ink(finding.severity.label, ink(for: finding.severity)) + "  "
                    + ink(finding.title, .heading)
            ]
            lines += wrapped(finding.detail, indent: 2)
            if let recommendation = finding.recommendation {
                lines += wrapped("Try: " + recommendation, ink: .good, indent: 2)
            }
            return lines
        }
    }

    // MARK: - Text

    private func heading(_ text: String) -> String { ink(text, .heading) }

    private func wrapped(_ text: String, ink style: Ink = .plain, indent: Int = 0) -> [String] {
        let margin = String(repeating: " ", count: indent)
        // Long lines are hard to follow, however wide the window is.
        return PlainText.wrap(text, width: max(20, min(width, 100) - indent))
            .map { margin + ink($0, style) }
    }

    private func ink(_ text: String, _ style: Ink) -> String {
        let text = PlainText.clean(text)
        return color && style != .plain ? "\u{1b}[\(style.rawValue)m\(text)\u{1b}[0m" : text
    }

    private func ink(for severity: Severity) -> Ink {
        switch severity {
        case .info:     return .plain
        case .low:      return .mild
        case .moderate: return .warning
        case .high:     return .bad
        case .critical: return .worst
        }
    }
}

/// How a step's time is put into words.
enum StepText {
    static func time(_ entry: QueryPipeline.Entry, in document: ExplainDocument) -> String {
        if let duration = entry.duration { return Fmt.duration(duration) }
        return entry.step == .execute && !document.hasActuals ? "not run" : "not timed"
    }
}

/// How a stage is put into words, in the report and in the explorer alike.
enum StageText {
    static func figures(_ stage: PlanStage) -> String {
        guard stage.wasExecuted else { return "never ran" }
        var parts = [Fmt.share(stage.share)]
        if let work = stage.work { parts.append(Fmt.duration(work)) }
        if let rows = stage.rows { parts.append("\(Fmt.rows(rows)) rows") }
        if let repeats = stage.repeats { parts.append("ran \(Fmt.rows(repeats)) times") }
        return parts.joined(separator: ", ")
    }

    /// The stage's nodes from the bottom up, which is the way rows move.
    static func members(_ stage: PlanStage, in document: ExplainDocument) -> String {
        stage.nodeIDs.reversed().compactMap { document.root.node(withID: $0) }
            .map { node in [node.title, node.subject].compactMap { $0 }.joined(separator: " ") }
            .joined(separator: ", ")
    }
}
