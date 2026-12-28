import LoblollyEngine
import Tint

/// The app's palette as terminal styles, so a color means the same in both.
struct ExplorerTheme {
    private let palette: Palette

    init(_ palette: Palette) { self.palette = palette }

    var base: Style { style(palette.textPrimary) }
    var strong: Style { style(palette.textPrimary, bold: true) }
    var secondary: Style { style(palette.textSecondary) }
    var faint: Style { style(palette.textTertiary) }
    var accent: Style { style(palette.accent) }
    var heading: Style { style(palette.accent, bold: true) }
    var border: Style { style(palette.separator) }
    var good: Style { style(palette.success) }
    /// Only a background, so a selected row keeps its colors.
    var selection: Style { Style(bg: color(palette.cardFillRaised)) }
    var currentTab: Style { Style(fg: color(palette.panel), bg: color(palette.accent), bold: true) }
    /// The part of the query a node answers for. The accent, not a heat or a
    /// severity color: it says where, and nothing about how bad.
    var linked: Style { currentTab }

    func heat(_ share: Double) -> Style { style(palette.heat(share)) }

    func severity(_ severity: Severity) -> Style {
        style(palette.severityColor(SeverityLevel(rawValue: severity.rawValue) ?? .info))
    }

    private func style(_ hex: HexColor, bold: Bool = false) -> Style {
        Style(fg: color(hex), bg: color(palette.panel), bold: bold)
    }

    private func color(_ hex: HexColor) -> Color {
        func byte(_ value: Double) -> UInt8 { UInt8(max(0, min(255, (value * 255).rounded()))) }
        return .rgb(byte(hex.red), byte(hex.green), byte(hex.blue))
    }
}
