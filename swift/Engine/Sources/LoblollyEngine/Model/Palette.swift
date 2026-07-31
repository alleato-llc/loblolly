import Foundation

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

    /// What the three text greys aim for, as WCAG contrast against `panel`.
    ///
    /// Targets rather than blend fractions, because a fraction means something
    /// different on every palette. Secondary and tertiary are additionally
    /// capped at a fraction of whatever primary actually achieves, so a
    /// deliberately soft palette keeps its hierarchy instead of having three
    /// greys collapse onto one value.
    enum TextContrast {
        static let primary = 5.5
        static let secondary = 4.0
        static let tertiary = 2.8
        static let secondaryShare = 0.70
        static let tertiaryShare = 0.50
    }

    /// `ink`, pushed away from the panel if the palette does not give it enough
    /// contrast to read.
    ///
    /// A no-op for eight of the ten shipped palettes. Both Solarized variants
    /// need it: Solarized's body text is base00 against base2, which is 3.6:1 --
    /// below the 4.5 floor for body text, and the whole hierarchy is derived
    /// downward from here, so leaving it means everything under it is worse.
    /// The push is toward black or white, so the hue survives.
    public var textPrimary: HexColor {
        let pole = panel.relativeLuminance > 0.18
            ? HexColor(red: 0, green: 0, blue: 0)
            : HexColor(red: 1, green: 1, blue: 1)
        guard ink.contrast(with: panel) < TextContrast.primary else { return ink }

        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if ink.blended(with: pole, amount: mid).contrast(with: panel)
                < TextContrast.primary {
                low = mid
            } else {
                high = mid
            }
        }
        return ink.blended(with: pole, amount: high)
    }

    /// Supporting text: recedes from primary but stays comfortably readable.
    public var textSecondary: HexColor {
        recede(to: TextContrast.secondary, share: TextContrast.secondaryShare)
    }

    /// The quietest text the app draws -- subjects, units, comments.
    ///
    /// Still held above 2.8:1 rather than allowed to fade into the panel.
    /// `muted` is not used as the starting point: on Nord it sits 0.07 from the
    /// surface and on Solarized Light it is *lighter* than the ink, so deriving
    /// downward from it produced text paler than the body copy it was meant to
    /// sit beneath.
    public var textTertiary: HexColor {
        recede(to: TextContrast.tertiary, share: TextContrast.tertiaryShare)
    }

    /// Walks from `textPrimary` toward the panel until contrast drops to the
    /// lower of `target` and `share` of what primary manages.
    private func recede(to target: Double, share: Double) -> HexColor {
        let primary = textPrimary
        let ceiling = primary.contrast(with: panel) * share
        return primary.blended(
            toward: panel,
            untilContrast: min(target, ceiling),
            against: panel)
    }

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

    /// How strongly a heat fill tints the panel it sits on.
    ///
    /// The breakdown pane draws text *over* its bars, so the fill has a ceiling:
    /// past roughly a fifth of the way to full heat, the tint eats enough
    /// contrast that the labels stop reading on the more saturated palettes.
    public enum HeatFill {
        public static let normal = 0.20
        /// Trivial rows recede further, but stay visible as bars.
        public static let recessed = 0.12
    }

    /// A heat bar as an opaque colour: `heat` composited onto the panel.
    ///
    /// Returned mixed rather than as a translucent overlay so the contrast of
    /// whatever is drawn on top is a property of the palette, and therefore
    /// testable. A view compositing its own alpha puts that decision -- and the
    /// legibility that depends on it -- somewhere no test can reach.
    public func heatFill(_ impact: Double, strength: Double = HeatFill.normal) -> HexColor {
        panel.blended(with: heat(impact), amount: strength)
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
