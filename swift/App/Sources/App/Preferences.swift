import Foundation
import Observation
import LoblollyEngine
import LoblollyPostgres

/// How the plain-language explanation of a node is presented.
enum HelpPresentation: String, CaseIterable, Identifiable, Sendable {
    /// Behind a "?" beside the node title, opening in a popover.
    case icon
    /// As a section in the pane, collapsed by default like any other.
    case inline

    var id: String { rawValue }

    var label: String {
        switch self {
        case .icon:   return "Behind a “?”"
        case .inline: return "Inline section"
        }
    }

    var detail: String {
        switch self {
        case .icon:
            return "A popover, opened from the node title. Nothing moves when it opens."
        case .inline:
            return "A section in the pane, collapsible like the rest. No “?” is shown."
        }
    }
}

/// How the toolbar offers to run a query.
enum RunButtonStyle: String, CaseIterable, Identifiable, Sendable {
    /// One button, running whatever the options menu currently says, ANALYZE
    /// included. What the app has always done.
    case single
    /// Two buttons. ANALYZE stops being a checkbox and becomes the choice you
    /// make by picking a button.
    case split

    var id: String { rawValue }

    var label: String {
        switch self {
        case .single: return "One button"
        case .split:  return "Separate buttons"
        }
    }

    var detail: String {
        switch self {
        case .single:
            return "Runs with whatever options are set, ANALYZE among them (⌘↩)."
        case .split:
            return "Explain (⌘↩) and Explain Analyze (⇧⌘↩) are separate buttons. "
                + "ANALYZE leaves the options menu, since the button decides it."
        }
    }
}

/// The user's choices about the interface: how the inspector is arranged, and
/// how queries are run.
///
/// Persisted, and deliberately so. Collapsing "Data access" is a statement
/// about what someone cares about, not about the node they happen to have
/// selected -- having it spring back open on the next click would be the
/// opposite of what collapsing it meant.
@MainActor
@Observable
final class Preferences {

    // MARK: Inspector

    var helpPresentation: HelpPresentation {
        didSet {
            UserDefaults.standard.set(helpPresentation.rawValue, forKey: Self.helpKey)
        }
    }

    // MARK: Running

    var runButtonStyle: RunButtonStyle {
        didSet {
            UserDefaults.standard.set(runButtonStyle.rawValue, forKey: Self.runStyleKey)
        }
    }

    /// Whether to collect the statement's own rows alongside its plan.
    ///
    /// Off by default, and it should stay that way: collecting them means
    /// running the statement a second time, so switching this on roughly
    /// doubles what every analysis costs the server. That is a fine trade when
    /// you want to see what came back and a bad one when you do not.
    var collectsResultRows: Bool {
        didSet {
            UserDefaults.standard.set(collectsResultRows, forKey: Self.collectRowsKey)
        }
    }

    /// How many rows to read before stopping.
    ///
    /// A ceiling on the fetch, not on what is visible: the grid pages through
    /// everything collected. It exists because the rows are read in one pass
    /// inside a transaction that is then rolled back, so "fetch more later" is
    /// not available -- see `QueryResult.pageCount(size:)`.
    var resultFetchLimit: Int {
        didSet {
            UserDefaults.standard.set(resultFetchLimit, forKey: Self.fetchLimitKey)
        }
    }

    /// Rows per page in the grid.
    var resultPageSize: Int {
        didSet {
            UserDefaults.standard.set(resultPageSize, forKey: Self.pageSizeKey)
        }
    }

    /// What the console starts in.
    ///
    /// Defaults to requiring a commit. The console is the one place in the app
    /// that changes data for real, and a wrong `DELETE` you have to confirm is
    /// a moment's annoyance where a wrong `DELETE` already applied is an
    /// afternoon with a backup.
    var consoleTransactionMode: ConsoleTransactionMode {
        didSet {
            UserDefaults.standard.set(
                consoleTransactionMode.rawValue, forKey: Self.consoleModeKey)
        }
    }

    static let fetchLimitChoices = [500, 2_000, 10_000, 50_000]
    static let pageSizeChoices = [25, 50, 100, 250, 500]

    /// The limit to pass to a run, or nil when rows are not wanted -- which is
    /// what tells the service not to execute the statement a second time.
    var rowLimitIfCollecting: Int? {
        collectsResultRows ? resultFetchLimit : nil
    }

    /// Sections the user has explicitly opened or closed, `true` for closed.
    ///
    /// Only choices the user actually made are recorded. A section absent from
    /// here falls back to its own default, which matters in both directions: a
    /// long dump like "All reported fields" starts shut, a metric group starts
    /// open, and a section added in a later version arrives at whatever it
    /// asked for rather than at whatever a bare set of names implied.
    private(set) var sectionStates: [String: Bool] {
        didSet {
            UserDefaults.standard.set(sectionStates, forKey: Self.sectionsKey)
        }
    }

    private static let helpKey = "dev.loblolly.inspector.help"
    private static let sectionsKey = "dev.loblolly.inspector.sections"
    private static let runStyleKey = "dev.loblolly.run.buttonStyle"
    private static let collectRowsKey = "dev.loblolly.run.collectRows"
    private static let fetchLimitKey = "dev.loblolly.run.fetchLimit"
    private static let pageSizeKey = "dev.loblolly.run.pageSize"
    private static let consoleModeKey = "dev.loblolly.console.transactionMode"

    init() {
        let defaults = UserDefaults.standard
        helpPresentation = defaults.string(forKey: Self.helpKey)
            .flatMap(HelpPresentation.init(rawValue:)) ?? .icon
        sectionStates = defaults.dictionary(forKey: Self.sectionsKey) as? [String: Bool] ?? [:]
        runButtonStyle = defaults.string(forKey: Self.runStyleKey)
            .flatMap(RunButtonStyle.init(rawValue:)) ?? .single
        collectsResultRows = defaults.bool(forKey: Self.collectRowsKey)
        // `integer(forKey:)` is 0 when unset, which is not a row count.
        let storedLimit = defaults.integer(forKey: Self.fetchLimitKey)
        resultFetchLimit = storedLimit > 0 ? storedLimit : 2_000
        let storedPageSize = defaults.integer(forKey: Self.pageSizeKey)
        resultPageSize = storedPageSize > 0 ? storedPageSize : 100
        consoleTransactionMode = defaults.string(forKey: Self.consoleModeKey)
            .flatMap(ConsoleTransactionMode.init(rawValue:)) ?? .manual
    }

    func isCollapsed(_ section: String, byDefault: Bool) -> Bool {
        sectionStates[section] ?? byDefault
    }

    func toggle(_ section: String, defaultCollapsed: Bool) {
        sectionStates[section] = !isCollapsed(section, byDefault: defaultCollapsed)
    }

    /// Forgets every choice, returning each section to its own default.
    func resetSections() {
        sectionStates = [:]
    }

    /// Whether anything is currently folded away against its default, which is
    /// what makes "Reset" worth offering.
    var hasCustomisedSections: Bool { !sectionStates.isEmpty }

    /// Whether the "?" affordance should be drawn. Nothing shows it when the
    /// explanation is already in the pane.
    var showsHelpIcon: Bool { helpPresentation == .icon }
}
