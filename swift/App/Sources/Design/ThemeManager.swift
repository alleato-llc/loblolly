import SwiftUI
import AppKit
import Observation
import LoblollyEngine

/// Which appearance the app should present.
enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case light, dark, system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light:  return "Light"
        case .dark:   return "Dark"
        case .system: return "System"
        }
    }
}

/// Owns the theme choice and resolves it to a concrete `Theme`.
///
/// A palette is chosen *per appearance* rather than outright, so "System" has
/// something to switch between: pick a light theme and a dark theme, and the
/// app follows macOS between them. Choosing Light or Dark explicitly pins it.
@MainActor
@Observable
final class ThemeManager {

    let catalog: ThemeCatalog

    var mode: AppearanceMode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            applyAppearance()
        }
    }

    var lightThemeName: String {
        didSet { UserDefaults.standard.set(lightThemeName, forKey: Self.lightKey) }
    }

    var darkThemeName: String {
        didSet { UserDefaults.standard.set(darkThemeName, forKey: Self.darkKey) }
    }

    /// What the system is currently showing. Fed from the root view's
    /// `@Environment(\.colorScheme)`, which is simpler and more reliable than
    /// observing `NSApp.effectiveAppearance` directly.
    var systemPrefersDark = true

    private static let modeKey = "dev.loblolly.appearanceMode"
    private static let lightKey = "dev.loblolly.lightTheme"
    private static let darkKey = "dev.loblolly.darkTheme"

    init(catalog: ThemeCatalog = .load()) {
        self.catalog = catalog
        let defaults = UserDefaults.standard
        mode = AppearanceMode(rawValue: defaults.string(forKey: Self.modeKey) ?? "")
            ?? .system
        lightThemeName = defaults.string(forKey: Self.lightKey)
            ?? catalog.defaultPalette(isDark: false).name
        darkThemeName = defaults.string(forKey: Self.darkKey)
            ?? catalog.defaultPalette(isDark: true).name
    }

    // MARK: Resolution

    /// Whether the app should currently render dark.
    var resolvedIsDark: Bool {
        switch mode {
        case .light:  return false
        case .dark:   return true
        case .system: return systemPrefersDark
        }
    }

    /// The palette in force right now.
    var currentPalette: Palette {
        let isDark = resolvedIsDark
        return catalog.palette(
            named: isDark ? darkThemeName : lightThemeName, isDark: isDark)
    }

    var current: Theme { Theme(palette: currentPalette) }

    /// Options for each picker. A palette's own `isDark` decides which list it
    /// belongs to, so a user theme lands in the right one automatically.
    var lightOptions: [Palette] { catalog.lightPalettes }
    var darkOptions: [Palette] { catalog.darkPalettes }

    // MARK: System chrome

    /// Pins AppKit's appearance so system-drawn controls — pickers, sheets,
    /// scrollers — match the theme instead of fighting it. `nil` hands control
    /// back to macOS.
    func applyAppearance() {
        switch mode {
        case .light:  NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark:   NSApp?.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp?.appearance = nil
        }
    }

    /// Opens the folder users drop custom themes into, creating it if needed.
    func revealUserThemesFolder() {
        guard let directory = ThemeCatalog.userThemesDirectory else { return }
        NSWorkspace.shared.open(directory)
    }
}
