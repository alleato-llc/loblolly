import Foundation

/// An sRGB colour that round-trips through `"#RRGGBB"` or `"#RRGGBBAA"`.
///
/// Ported from the sibling `soroban` project so a theme file written for either
/// app reads the same way. Deliberately not a SwiftUI `Color`: keeping the model
/// free of SwiftUI is what lets the derivation below be unit-tested, since the
/// test target compiles `Model`/`Analysis`/`Layout`/`Query` only.
public struct HexColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8,
              let value = UInt64(text, radix: 16) else { return nil }
        let channel: (Int) -> Double = { Double((value >> $0) & 0xFF) / 255 }
        if text.count == 8 {
            self.init(red: channel(24), green: channel(16),
                      blue: channel(8), alpha: channel(0))
        } else {
            self.init(red: channel(16), green: channel(8), blue: channel(0))
        }
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = HexColor(hex: text) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "expected #RRGGBB or #RRGGBBAA, got '\(text)'"))
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hexString)
    }

    public var hexString: String {
        let byte: (Double) -> String = { String(format: "%02X", Int(($0 * 255).rounded())) }
        var text = "#" + byte(red) + byte(green) + byte(blue)
        if alpha < 1 { text += byte(alpha) }
        return text
    }

    /// Perceived brightness, 0...1, using the Rec. 601 weighting.
    ///
    /// Used to check that derived colours stay far enough apart to read, which
    /// is the thing most likely to break on an unusual palette.
    public var luminance: Double {
        0.299 * red + 0.587 * green + 0.114 * blue
    }

    /// Linear interpolation toward another colour. `amount` 0 returns self.
    public func blended(with other: HexColor, amount: Double) -> HexColor {
        let t = min(max(amount, 0), 1)
        return HexColor(
            red: red + (other.red - red) * t,
            green: green + (other.green - green) * t,
            blue: blue + (other.blue - blue) * t,
            alpha: alpha + (other.alpha - alpha) * t)
    }

    /// Moves toward black. Used for the canvas vignette.
    public func darkened(_ amount: Double) -> HexColor {
        blended(with: HexColor(red: 0, green: 0, blue: 0), amount: amount)
    }
}

/// A named colour scheme: the nine semantic roles, and whether it is dark.
///
/// The role set is deliberately identical to `rime::theme::Palette` in the
/// sibling `dorado` project, so the two apps can share theme files and offer
/// the same menu.
public struct Palette: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    public var isDark: Bool

    /// Window background.
    public var bg: HexColor
    /// Raised surfaces: panels, cards.
    public var surface: HexColor
    /// Primary text.
    public var ink: HexColor
    /// Secondary text and de-emphasised marks.
    public var muted: HexColor
    /// Dividers and borders.
    public var hairline: HexColor
    /// Selection and interactive affordances.
    public var accent: HexColor
    /// "Fine" — the low end of both ramps.
    public var success: HexColor
    /// "Worth a look" — the middle of both ramps.
    public var warn: HexColor
    /// "Wrong" — the top of both ramps.
    public var danger: HexColor

    public var id: String { name }
}

// MARK: - Derived roles

/// Loblolly draws more than nine things, so the rest are derived.
///
/// The severity mapping needs no fudging — `success`/`warn`/`danger` are
/// exactly what a severity ramp is for, which is why adopting rime's role set
/// works at all. The greys and the heat ramp are interpolations between roles,
/// so they stay in the palette's own colour family rather than being bolted on.
extension Palette {

    // MARK: Surfaces

    public var canvasBase: HexColor { bg }

    /// The canvas darkens toward its edges so cards read as lit objects on a
    /// recessed surface. On a light palette pushing further toward black would
    /// look like grime, so the shift is gentler.
    public var canvasVignette: HexColor { bg.darkened(isDark ? 0.55 : 0.14) }

    public var panel: HexColor { surface }

    /// Slightly off `panel`, for nested fills like stat tiles.
    public var panelAlt: HexColor { surface.blended(with: bg, amount: 0.45) }

    public var separator: HexColor { hairline }

    public var cardFill: HexColor { surface }

    /// A raised card catches more light at the top, so it leans toward `ink`.
    public var cardFillRaised: HexColor { surface.blended(with: ink, amount: 0.10) }

    // MARK: Text

    public var textPrimary: HexColor { ink }

    /// `muted` lifted slightly toward `ink`.
    ///
    /// Not `muted` raw: Nord's muted sits only 0.07 luminance above its
    /// surface, so used unchanged it is barely legible on a panel. A small lift
    /// clears that without changing the hue the palette intended.
    public var textSecondary: HexColor { muted.blended(with: ink, amount: 0.20) }

    /// Quieter than secondary, expressed as a fraction of the distance back to
    /// the panel it is drawn on.
    ///
    /// Deliberately relative to `panel` rather than an absolute step toward
    /// `bg`. On a palette whose muted already sits near its surface, a fixed
    /// step toward the background walks straight through the panel and the text
    /// disappears; scaling by the palette's own contrast cannot.
    public var textTertiary: HexColor { textSecondary.blended(with: panel, amount: 0.45) }

    // MARK: Severity

    /// The five-level ramp, straight off the semantic roles.
    ///
    /// `.high` sits between warn and danger because rime has no fourth level,
    /// and an interpolation reads correctly on every palette tried.
    public func severityColor(_ level: SeverityLevel) -> HexColor {
        switch level {
        case .info:     return muted
        case .low:      return success
        case .moderate: return warn
        case .high:     return warn.blended(with: danger, amount: 0.55)
        case .critical: return danger
        }
    }

    // MARK: Heat

    /// Stops for the "share of work" ramp, cheap to expensive.
    ///
    /// Four stops rather than two: a straight `muted → danger` blend passes
    /// through mud on most palettes, whereas routing via `success` and `warn`
    /// keeps every midpoint a colour the palette already contains.
    public var heatStops: [(position: Double, color: HexColor)] {
        [
            (0.00, muted.blended(with: success, amount: 0.35)),
            (0.30, success),
            (0.62, warn),
            (1.00, danger),
        ]
    }

    /// The heat colour at `impact`, 0...1.
    public func heat(_ impact: Double) -> HexColor {
        Self.interpolate(heatStops, at: impact)
    }

    // MARK: SQL syntax

    /// Colours for the editor's token types.
    ///
    /// Mapped onto roles rather than invented so a theme stays coherent: the
    /// accent marks keywords the way it marks selection, and literals borrow
    /// the same warn/success pair the severity ramp uses.
    public var syntaxKeyword: HexColor { accent }
    public var syntaxString: HexColor { warn }

    /// `success` pulled toward `warn`.
    ///
    /// Not `success` raw: Phosphor defines `accent` and `success` as the same
    /// green, which would render keywords and numbers identically. Shifting
    /// literals toward the other literal colour separates them on every
    /// palette without leaving the palette's own range.
    public var syntaxNumber: HexColor { success.blended(with: warn, amount: 0.40) }

    public var syntaxComment: HexColor { textTertiary }
    public var syntaxQuotedIdentifier: HexColor { success.blended(with: accent, amount: 0.45) }
    public var syntaxOperator: HexColor { muted }

    // MARK: Interpolation

    /// Linear interpolation across sorted stops.
    public static func interpolate(
        _ stops: [(position: Double, color: HexColor)],
        at value: Double
    ) -> HexColor {
        let clamped = min(max(value, 0), 1)
        guard let first = stops.first else {
            return HexColor(red: 0.5, green: 0.5, blue: 0.5)
        }
        if clamped <= first.position { return first.color }
        guard let last = stops.last else { return first.color }
        if clamped >= last.position { return last.color }

        for (lower, upper) in zip(stops, stops.dropFirst())
        where clamped >= lower.position && clamped <= upper.position {
            let span = upper.position - lower.position
            let t = span > 0 ? (clamped - lower.position) / span : 0
            return lower.color.blended(with: upper.color, amount: t)
        }
        return last.color
    }
}

/// Severity as the palette sees it.
///
/// A separate enum from `Analysis`'s `Severity` so `Model` does not depend on
/// `Analysis`; `Design` bridges the two. The cases are identical by design and
/// a test asserts they stay in step.
public enum SeverityLevel: Int, CaseIterable, Sendable {
    case info = 0
    case low
    case moderate
    case high
    case critical
}
