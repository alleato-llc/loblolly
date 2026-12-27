import Foundation
import Observation

/// A place in the window. Fixed: the window's shape does not change, only what
/// sits in each part of it.
enum PanelSlot: String, CaseIterable, Sendable {
    case leftTop, leftBottom, primary, right, bottom
}

/// A thing that can be shown in a slot.
enum Panel: String, CaseIterable, Identifiable, Sendable {
    case query, breakdown, canvas, inspector, output

    var id: String { rawValue }

    var title: String {
        switch self {
        case .query:     return "QUERY"
        case .breakdown: return "BREAKDOWN"
        case .canvas:    return "PLAN"
        case .inspector: return "ANALYSIS"
        case .output:    return "OUTPUT"
        }
    }

    /// Where this panel lives when nothing has been maximised.
    var home: PanelSlot {
        switch self {
        case .query:     return .leftTop
        case .breakdown: return .leftBottom
        case .canvas:    return .primary
        case .inspector: return .right
        case .output:    return .bottom
        }
    }
}

/// Which panel is in which slot, and which are folded shut.
///
/// Maximising is a *swap*, not a mode: the panel you maximise trades places
/// with whatever is in the middle. That keeps every panel on screen and makes
/// the gesture its own inverse -- maximise the breakdown, the plan goes where
/// the breakdown was; press it again and they change back. A mode that hid the
/// other panels would need somewhere to put them and something to remember.
@MainActor
@Observable
final class PanelLayout {

    private(set) var occupants: [PanelSlot: Panel]
    private(set) var collapsed: Set<Panel>

    private static let occupantsKey = "dev.loblolly.layout.occupants"
    private static let collapsedKey = "dev.loblolly.layout.collapsed"

    init() {
        let defaults = UserDefaults.standard
        let stored = defaults.dictionary(forKey: Self.occupantsKey) as? [String: String]
        occupants = Self.validated(stored)
        collapsed = Set((defaults.stringArray(forKey: Self.collapsedKey) ?? [])
            .compactMap(Panel.init(rawValue:)))
        // A panel in the middle is never collapsed -- see `canCollapse`. Stored
        // state from an older layout could disagree.
        collapsed.remove(occupants[.primary] ?? .canvas)
    }

    /// Rebuilds the slot map from storage, falling back to the default layout
    /// if what was stored is not a permutation of the panels.
    ///
    /// A dropped or duplicated entry would mean a panel that cannot be reached
    /// from anywhere, so a partially valid map is not worth salvaging.
    private static func validated(_ stored: [String: String]?) -> [PanelSlot: Panel] {
        guard let stored else { return defaultOccupants }

        var map: [PanelSlot: Panel] = [:]
        for (slotName, panelName) in stored {
            guard let slot = PanelSlot(rawValue: slotName),
                  let panel = Panel(rawValue: panelName)
            else { return defaultOccupants }
            map[slot] = panel
        }
        guard Set(map.keys) == Set(PanelSlot.allCases),
              Set(map.values) == Set(Panel.allCases)
        else { return defaultOccupants }
        return map
    }

    private static var defaultOccupants: [PanelSlot: Panel] {
        Dictionary(uniqueKeysWithValues: Panel.allCases.map { ($0.home, $0) })
    }

    // MARK: - Reading

    func panel(in slot: PanelSlot) -> Panel {
        occupants[slot] ?? Panel.allCases.first { $0.home == slot } ?? .canvas
    }

    func slot(of panel: Panel) -> PanelSlot {
        occupants.first { $0.value == panel }?.key ?? panel.home
    }

    var primary: Panel { panel(in: .primary) }

    func isMaximised(_ panel: Panel) -> Bool { primary == panel }

    func isCollapsed(_ panel: Panel) -> Bool { collapsed.contains(panel) }

    /// Whether this panel may be folded shut.
    ///
    /// Everything except whatever is currently in the middle. Collapsing that
    /// would leave the window's largest area showing a title bar and nothing
    /// else -- and since maximising is a swap, there is always exactly one
    /// panel in that position, so the rule needs no special cases.
    func canCollapse(_ panel: Panel) -> Bool { panel != primary }

    // MARK: - Changing

    /// Swaps `panel` with whatever is in the middle, or back again if it is
    /// already there.
    func toggleMaximised(_ requested: Panel) {
        let middle = primary
        // Restoring the panel in the middle is the same swap, applied to
        // whatever it displaced.
        let panel = requested == middle ? self.panel(in: requested.home) : requested
        guard panel != middle else { return }

        let home = slot(of: panel)
        occupants[.primary] = panel
        occupants[home] = middle
        // The middle can never be collapsed, and the panel arriving there
        // certainly must not be.
        collapsed.remove(panel)
        persist()
    }

    /// Puts the plan back in the middle. Used by the menu, where "restore"
    /// needs to work without knowing what was swapped.
    func restoreDefaultLayout() {
        occupants = Self.defaultOccupants
        collapsed.remove(.canvas)
        persist()
    }

    var isDefaultLayout: Bool { occupants == Self.defaultOccupants }

    func toggleCollapsed(_ panel: Panel) {
        guard canCollapse(panel) else { return }
        if collapsed.contains(panel) {
            collapsed.remove(panel)
        } else {
            collapsed.insert(panel)
        }
        persist()
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(
            Dictionary(uniqueKeysWithValues:
                occupants.map { ($0.key.rawValue, $0.value.rawValue) }),
            forKey: Self.occupantsKey)
        defaults.set(collapsed.map(\.rawValue), forKey: Self.collapsedKey)
    }
}
