import Foundation
import Observation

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

/// What the user has chosen about the inspector: which sections are folded
/// away, and how node explanations are shown.
///
/// Persisted, and deliberately so. Collapsing "Data access" is a statement
/// about what someone cares about, not about the node they happen to have
/// selected -- having it spring back open on the next click would be the
/// opposite of what collapsing it meant.
@MainActor
@Observable
final class InspectorPreferences {

    var helpPresentation: HelpPresentation {
        didSet {
            UserDefaults.standard.set(helpPresentation.rawValue, forKey: Self.helpKey)
        }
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

    init() {
        let defaults = UserDefaults.standard
        helpPresentation = defaults.string(forKey: Self.helpKey)
            .flatMap(HelpPresentation.init(rawValue:)) ?? .icon
        sectionStates = defaults.dictionary(forKey: Self.sectionsKey) as? [String: Bool] ?? [:]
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
