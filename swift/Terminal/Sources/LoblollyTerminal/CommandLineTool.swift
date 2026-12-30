import Foundation
import LoblollyEngine

/// The `loblolly` command.
public enum CommandLineTool {
    /// Runs it and returns the exit status: 0, 1 for a failure, 2 for a command
    /// line that makes no sense, 3 when `--fail-on` found something.
    public static func run(arguments: [String], environment: [String: String]) -> Int32 {
        do {
            let invocation = try Invocation(arguments: arguments)
            if invocation.showHelp {
                print(Invocation.help)
                return 0
            }
            return try run(invocation, environment: environment)
        } catch let error as UsageError {
            complain("\(error.message)\nTry loblolly --help.")
            return 2
        } catch {
            complain(message(for: error))
            return 1
        }
    }

    private static func run(
        _ invocation: Invocation, environment: [String: String]
    ) throws -> Int32 {
        let isTerminal = isatty(STDOUT_FILENO) == 1
        let style = TextStyle(
            width: isTerminal ? terminalWidth() : 100,
            color: invocation.color && isTerminal && environment["NO_COLOR"] == nil)
        let source = invocation.source
            ?? (isatty(STDIN_FILENO) == 0 ? .plans(paths: ["-"]) : nil)
        guard source != nil || invocation.foreignKeys else {
            throw UsageError("Give a plan to read, or a query with -c.")
        }

        // First, so that a mistake in a file is not found out after a long query.
        let rules = try RulesFile.settings(invocation.rules, environment: environment)
        let runner = try Runner(invocation, environment: environment, rules: rules)
        let batch = BatchReport(style: style)
        if invocation.foreignKeys {
            let keys = try runner.foreignKeys()
            print(invocation.json ? AuditFile.json(foreignKeys: keys) : batch.foreignKeys(keys))
            return 0
        }
        guard let source else { return 0 }
        let baseline = try invocation.baseline.map(runner.baseline)
        let sources = try QuerySource.all(in: source)

        if sources.count == 1, !sources[0].isReport, !invocation.json, baseline == nil {
            let (plan, nested) = try runner.plan(sources[0])
            if invocation.interactive {
                try TerminalApp.run(plan, light: invocation.lightTheme)
                return 0
            }
            print(TextReport(plan: plan, style: style).text(sections: invocation.sections)
                + (invocation.nested ? "\n\n" + batch.nested(nested) : ""))
            var report = plan.report(name: "")
            report.nested = nested
            return status(invocation.failOn, [report], nil)
        }
        if invocation.interactive {
            throw UsageError("--tui shows one plan, and there are several here.")
        }
        if invocation.hasSections {
            throw UsageError("--only is for the report on one plan, and there are several here.")
        }

        let reports = QueryReport.ranked(try sources.map(runner.report), by: invocation.order)
        let comparison = baseline.map { AuditComparison(before: $0, after: reports) }
        if invocation.json {
            print(AuditFile.json(reports, comparison: comparison))
        } else {
            let note = rules.note.map { "\n\n" + style.wrapped($0, .faint).joined(separator: "\n") }
            print((comparison.map(batch.comparison) ?? batch.text(reports)) + (note ?? ""))
        }
        return status(invocation.failOn, reports, comparison)
    }

    private static func status(
        _ threshold: Severity?, _ reports: [QueryReport], _ comparison: AuditComparison?
    ) -> Int32 {
        guard reports.allSatisfy({ $0.error == nil }) else { return 1 }
        guard let threshold else { return 0 }
        let isReached: Bool
        if let comparison {
            // A query that was not there before has nothing but new findings.
            isReached = comparison.pairs.contains { $0.added.contains { $0.severity >= threshold } }
                || reports.contains { comparison.new.contains($0.name) && $0.reaches(threshold) }
        } else {
            isReached = reports.contains { $0.reaches(threshold) }
        }
        guard isReached else { return 0 }
        complain("There are \(comparison == nil ? "" : "new ")findings of severity "
            + "\(threshold.name) or worse.")
        return 3
    }

    private static func terminalWidth() -> Int {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return 100 }
        return Int(size.ws_col)
    }

    static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    static func complain(_ message: String) {
        // Or what was printed before could come out after it.
        fflush(stdout)
        FileHandle.standardError.write(Data("loblolly: \(PlainText.clean(message, keepingLines: true))\n".utf8))
    }
}
