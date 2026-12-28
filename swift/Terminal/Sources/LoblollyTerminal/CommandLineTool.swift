import Foundation
import LoblollyEngine
import LoblollyPostgres

/// The `loblolly` command.
public enum CommandLineTool {
    /// Runs it and returns the exit status: 0, 1 for a failure, 2 for a command
    /// line that makes no sense.
    public static func run(arguments: [String], environment: [String: String]) -> Int32 {
        do {
            let invocation = try Invocation(arguments: arguments)
            if invocation.showHelp {
                print(Invocation.help)
                return 0
            }
            // First, so that a mistake in the file is not found out after a long
            // query.
            let rules = try RulesFile.settings(invocation.rules, environment: environment)
            let plan = try load(invocation, rules: rules, environment: environment)
            if invocation.interactive {
                try TerminalApp.run(plan, light: invocation.lightTheme)
            } else {
                let isTerminal = isatty(STDOUT_FILENO) == 1
                let report = TextReport(
                    plan: plan,
                    width: isTerminal ? terminalWidth() : 100,
                    color: invocation.color && isTerminal && environment["NO_COLOR"] == nil)
                print(report.text(sections: invocation.sections))
            }
            return 0
        } catch let error as UsageError {
            complain("\(error.message)\nTry loblolly --help.")
            return 2
        } catch {
            complain(message(for: error))
            return 1
        }
    }

    private static func load(
        _ invocation: Invocation, rules: RuleSettings, environment: [String: String]
    ) throws -> LoadedPlan {
        guard let source = invocation.source
                ?? (isatty(STDIN_FILENO) == 0 ? .plan(path: "-") : nil)
        else { throw UsageError("Give a plan to read, or a query with -c.") }

        let sql: String
        switch source {
        case .plan(let path): return try LoadedPlan(json: contents(of: path), rules: rules)
        case .sql(let text): sql = text
        case .sqlFile(let path): sql = try contents(of: path)
        }
        let connection = try Connection(
            options: invocation.connection, environment: environment,
            timeoutSeconds: invocation.timeoutSeconds)
        let analyze = invocation.analyze
        return try waiting {
            try await LoadedPlan.explaining(sql, analyze: analyze, on: connection, rules: rules)
        }
    }

    private static func contents(of path: String) throws -> String {
        let data = path == "-"
            ? FileHandle.standardInput.readDataToEndOfFile()
            : try Data(contentsOf: URL(fileURLWithPath: path))
        return String(decoding: data, as: UTF8.self)
    }

    private static func terminalWidth() -> Int {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return 100 }
        return Int(size.ws_col)
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static func complain(_ message: String) {
        FileHandle.standardError.write(Data("loblolly: \(PlainText.clean(message, keepingLines: true))\n".utf8))
    }

    /// Runs async work to completion from synchronous code. Safe here because
    /// the work never needs the main thread this blocks.
    private static func waiting<T: Sendable>(
        _ body: @escaping @Sendable () async throws -> T
    ) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}

/// Written once before the semaphore is signalled and read once after.
private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}
