import Foundation
import LoblollyEngine

/// Many queries as text: a line for each with what was found on it, and what
/// changed since an earlier run.
struct BatchReport {
    let style: TextStyle

    func text(_ reports: [QueryReport]) -> String {
        let good = reports.filter { $0.error == nil }
        let failed = reports.filter { $0.error != nil }
        var title = "\(Self.counted(reports.count, "query", "queries")), "
            + "\(reports.filter { $0.severity != nil }.count) with findings"
        if !failed.isEmpty { title += ", \(failed.count) failed" }
        var lines = [
            style.ink(title, .heading),
            style.ink("worst        pages      time  query", .faint),
        ]
        for report in good {
            let worst = report.severity
            lines.append([
                style.ink(PlainText.left(worst?.label ?? "—", 8), worst.map(TextStyle.Ink.init) ?? .faint),
                PlainText.right(Fmt.rows(report.pages), 8),
                PlainText.right(Fmt.duration(report.executionMs), 8),
                style.ink(report.name, .heading),
            ].joined(separator: "  "))
            lines += problems(report, indent: 2)
            for nested in report.nested where nested.severity != nil {
                lines.append(style.ink("  in a function: \(nested.name)", .faint))
                lines += problems(nested, indent: 4)
            }
        }
        if !failed.isEmpty { lines += ["", style.ink("FAILED", .heading)] }
        for report in failed {
            lines.append(style.ink(report.name, .heading))
            lines += style.wrapped(report.error ?? "", .bad, indent: 2)
        }
        return lines.joined(separator: "\n")
    }

    /// The statements that functions ran for one query.
    func nested(_ reports: [QueryReport]) -> String {
        var lines = [style.ink("INSIDE FUNCTIONS", .heading)]
        if reports.isEmpty { lines.append("None that the server reported.") }
        for report in reports {
            let times = report.calls > 1 ? ", ran \(Fmt.rows(report.calls)) times" : ""
            lines.append(
                "\(Fmt.duration(report.executionMs)), \(Fmt.rows(report.pages)) pages\(times)")
            lines += style.wrapped(report.name, .faint, indent: 2)
            lines += problems(report, indent: 2)
        }
        return lines.joined(separator: "\n")
    }

    func comparison(_ comparison: AuditComparison) -> String {
        let pairs = comparison.pairs
        let fixed = pairs.reduce(0) { $0 + $1.fixed.count }
        let added = pairs.reduce(0) { $0 + $1.added.count }
        var lines = [
            style.ink(
                "\(Self.counted(pairs.count, "query", "queries")) compared: "
                + "\(Self.counted(fixed, "finding", "findings")) fixed, \(added) new", .heading)
        ]
        for pair in pairs {
            lines.append(style.ink(pair.after.name, .heading))
            lines += text(pair)
        }
        for (title, names) in [
            ("Only in the earlier run", comparison.gone), ("Only in this run", comparison.new),
        ] where !names.isEmpty {
            lines += style.wrapped("\(title): \(names.joined(separator: ", ")).", .faint)
        }
        return lines.joined(separator: "\n")
    }

    private func text(_ pair: AuditComparison.Pair) -> [String] {
        let (before, after) = (pair.before, pair.after)
        let failed = [("before", before.error), ("now", after.error)].flatMap { when, error in
            error.map { style.wrapped("Failed \(when): \($0)", .bad, indent: 2) } ?? []
        }
        guard failed.isEmpty else { return failed }
        return [
            "  pages \(Fmt.rows(before.pages)) → \(Fmt.rows(after.pages))"
                + Self.change(before.pages, after.pages),
            "  time \(Fmt.duration(before.executionMs)) → \(Fmt.duration(after.executionMs))"
                + Self.change(before.executionMs, after.executionMs),
        ]
        + pair.fixed.map { "  \(style.ink("Fixed", .good))  \(PlainText.clean($0.title))" }
        + pair.added.flatMap { finding in
            ["  \(style.ink("New", .init(finding.severity)))  \(PlainText.clean(finding.title))"]
                + style.index(finding.index, indent: 4)
        }
    }

    func foreignKeys(_ keys: [ForeignKey]) -> String {
        var lines = [style.ink("FOREIGN KEYS WITH NO INDEX", .heading)]
        if keys.isEmpty { lines.append("None.") }
        for key in keys {
            lines.append("\(style.ink(key.table, .heading))  \(Fmt.rows(key.rows)) rows")
            lines += style.wrapped("\(key.name) refers to \(key.references).", indent: 2)
            lines += style.index(key.index, indent: 2)
        }
        return lines.joined(separator: "\n")
    }

    /// Only what is wrong, by its title: what to do about each is a run of that
    /// query alone away.
    private func problems(_ report: QueryReport, indent: Int) -> [String] {
        report.problems.flatMap { finding in
            [
                String(repeating: " ", count: indent)
                    + style.ink(finding.severity.label, .init(finding.severity))
                    + "  " + PlainText.clean(finding.title)
            ] + style.index(finding.index, indent: indent + 2)
        }
    }

    private static func counted(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    /// ` (-42%)`, or nothing when there is nothing to take a share of.
    private static func change(_ before: Double?, _ after: Double?) -> String {
        guard let before, let after, before > 0 else { return "" }
        let percent = ((after - before) / before * 100).rounded()
        return percent == 0 ? " (the same)" : String(format: " (%+.0f%%)", percent)
    }
}
