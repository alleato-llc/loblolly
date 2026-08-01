import Foundation
import Observation
import LoblollyEngine

/// One thing that happened in the console, in order.
struct ConsoleEntry: Identifiable, Sendable {
    enum Body: Sendable {
        case rows(QueryResult)
        case status(String)
        case failure(String)
        case help
    }

    let id: Int
    /// What was typed, as typed.
    let command: String
    let body: Body
    let duration: Double?
}

/// The console's state: the scrollback, the history, and the session.
///
/// Statements here are *not* rolled back, unlike everything the analyzer runs.
/// A console that quietly undid your work would be worse than one that does
/// it -- you would believe the `INSERT` had happened. That difference is
/// visible in the pane rather than buried here.
@MainActor
@Observable
final class ConsoleModel {

    private(set) var entries: [ConsoleEntry] = []
    private(set) var isRunning = false
    /// One field per line, for rows too wide to read across.
    var isExpanded = false
    var reportsTiming = true

    /// Everything typed this session, newest last. Up and Down walk it.
    private(set) var history: [String] = []
    private var historyCursor: Int?

    private let session = ConsoleSession()
    private var nextID = 0

    /// Enough to fill the pane several times over without holding a table in
    /// memory. The console is for looking, not for exporting.
    private static let rowLimit = 500

    // MARK: - Running

    func run(_ input: String, settings: ConnectionSettings, password: String?) async {
        let command = ConsoleParser.parse(input)
        guard command != .empty else { return }

        remember(input)

        switch command {
        case .empty:
            return
        case .clear:
            entries = []
            return
        case .help:
            append(input, .help, duration: nil)
            return
        case .toggle(let toggle):
            apply(toggle, typed: input)
            return
        case .unknown(let name):
            append(input, .failure(
                "\\\(name) is not a console command. \\? lists the ones that are."),
                duration: nil)
            return
        case .sql(let sql):
            await execute(sql, typed: input, settings: settings, password: password)
        case .catalogue(let sql, let label):
            await execute(sql, typed: label, settings: settings, password: password)
        }
    }

    private func execute(
        _ sql: String,
        typed: String,
        settings: ConnectionSettings,
        password: String?
    ) async {
        isRunning = true
        let outcome = await session.run(
            sql,
            settings: settings,
            password: password?.isEmpty == false ? password : nil,
            rowLimit: Self.rowLimit)
        isRunning = false

        switch outcome {
        case .rows(let result):
            append(typed, .rows(result), duration: result.duration)
        case .status(let message, let duration):
            append(typed, .status(message), duration: duration)
        case .failed(let message):
            append(typed, .failure(message), duration: nil)
        }
    }

    private func apply(_ toggle: ConsoleToggle, typed: String) {
        switch toggle {
        case .expanded:
            isExpanded.toggle()
            append(typed, .status(
                "Expanded display is \(isExpanded ? "on" : "off")."), duration: nil)
        case .timing:
            reportsTiming.toggle()
            append(typed, .status(
                "Timing is \(reportsTiming ? "on" : "off")."), duration: nil)
        }
    }

    private func append(_ command: String, _ body: ConsoleEntry.Body, duration: Double?) {
        entries.append(ConsoleEntry(
            id: nextID, command: command, body: body, duration: duration))
        nextID += 1
    }

    func clear() { entries = [] }

    func disconnect() async {
        await session.disconnect()
        append("", .status("Disconnected. The next statement opens a new session."),
               duration: nil)
    }

    // MARK: - History

    private func remember(_ input: String) {
        historyCursor = nil
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, history.last != trimmed else { return }
        history.append(trimmed)
    }

    /// The previous entry, or nil at the start of history.
    func previousInHistory() -> String? {
        guard !history.isEmpty else { return nil }
        let next = (historyCursor ?? history.count) - 1
        guard next >= 0 else { return nil }
        historyCursor = next
        return history[next]
    }

    /// The next entry, or an empty string when walking back off the end --
    /// which is how a shell returns you to a blank prompt.
    func nextInHistory() -> String? {
        guard let cursor = historyCursor else { return nil }
        let next = cursor + 1
        guard next < history.count else {
            historyCursor = nil
            return ""
        }
        historyCursor = next
        return history[next]
    }
}
