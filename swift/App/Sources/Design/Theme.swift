import SwiftUI
import AppKit
import LoblollyEngine

/// The resolved look of the app: a `Palette` plus the SwiftUI conversions.
///
/// This was an enum of `static let` colours built from light/dark pairs. It is
/// a value now so a theme can be chosen at runtime — views read it from the
/// environment, and changing it re-renders everything that depends on it.
///
/// Only the *colour* members moved. Node symbols and the font scale do not vary
/// by palette and stay static, so `Theme.symbol(for:)` and `Theme.cardTitle`
/// are still used unqualified.
struct Theme: Equatable, Sendable {
    let palette: Palette

    init(palette: Palette = .builtInDark) {
        self.palette = palette
    }

    // MARK: - Surfaces

    var canvasBase: Color { palette.canvasBase.color }
    var canvasVignette: Color { palette.canvasVignette.color }
    var panel: Color { palette.panel.color }
    var panelAlt: Color { palette.panelAlt.color }
    var separator: Color { palette.separator.color }
    var cardFill: Color { palette.cardFill.color }
    var cardFillRaised: Color { palette.cardFillRaised.color }

    // MARK: - Text

    var textPrimary: Color { palette.textPrimary.color }
    var textSecondary: Color { palette.textSecondary.color }
    var textTertiary: Color { palette.textTertiary.color }

    var accent: Color { palette.accent.color }

    // MARK: - Syntax
    //
    // The SQL editor takes these as NSColors through `syntaxColor(for:)`; the
    // JSON outline is plain SwiftUI and wants them as Colors. Same roles, so
    // the two surfaces cannot drift apart.

    var syntaxKeyword: Color { palette.syntaxKeyword.color }
    var syntaxString: Color { palette.syntaxString.color }
    var syntaxNumber: Color { palette.syntaxNumber.color }

    // MARK: - Severity

    /// Bridges `Analysis`'s `Severity` onto the palette's own level enum, which
    /// exists so `Model` need not depend on `Analysis`.
    func color(for severity: Severity) -> Color {
        palette.severityColor(severity.paletteLevel).color
    }

    /// What a node glows with. Deliberately the same hue as `color(for:)` —
    /// glow is drawn at low opacity over the card, and a separate, more
    /// saturated ramp left the two disagreeing on tinted palettes.
    func glow(for severity: Severity) -> Color {
        palette.severityColor(severity.paletteLevel).color
    }

    // MARK: - Heat

    /// Tint for a node's share of the plan's work: cool for cheap, hot for
    /// expensive.
    func heat(_ impact: Double) -> Color {
        palette.heat(impact).color
    }

    /// The same tint mixed into the panel, for a fill that carries text.
    func heatFill(_ impact: Double, strength: Double) -> Color {
        palette.heatFill(impact, strength: strength).color
    }

    // MARK: - SQL syntax

    /// `nil` for token kinds that should keep the editor's default colour.
    func syntaxColor(for kind: SQLToken.Kind) -> NSColor? {
        switch kind {
        case .keyword:          return NSColor(palette.syntaxKeyword.color)
        case .string:           return NSColor(palette.syntaxString.color)
        case .number:           return NSColor(palette.syntaxNumber.color)
        case .comment:          return NSColor(palette.syntaxComment.color)
        case .quotedIdentifier: return NSColor(palette.syntaxQuotedIdentifier.color)
        case .op, .punctuation: return NSColor(palette.syntaxOperator.color)
        case .identifier, .whitespace: return nil
        }
    }

    // MARK: - Node kind identity (palette-independent)

    /// SF Symbol shown on a node card, so the plan's structure is readable at a
    /// glance without reading any text.
    static func symbol(for kind: NodeKind) -> String {
        switch kind {
        case .seqScan:            return "list.bullet.rectangle"
        case .indexScan, .indexOnlyScan:
            return "magnifyingglass"
        case .bitmapHeapScan, .bitmapIndexScan:
            return "square.grid.3x3.fill"
        case .nestedLoop:         return "arrow.triangle.2.circlepath"
        case .hashJoin:           return "number.square"
        case .mergeJoin:          return "arrow.triangle.merge"
        case .hash:               return "number"
        case .sort, .incrementalSort:
            return "arrow.up.arrow.down"
        case .aggregate, .hashAggregate, .groupAggregate:
            return "sum"
        case .windowAgg:          return "chart.bar.xaxis"
        case .gather, .gatherMerge:
            return "arrow.triangle.branch"
        case .append, .mergeAppend:
            return "rectangle.stack"
        case .limit:              return "arrow.down.to.line"
        case .materialize:        return "tray.full"
        case .memoize:            return "bolt.horizontal"
        case .cteScan, .workTableScan, .recursiveUnion:
            return "arrow.triangle.turn.up.right.circle"
        case .subqueryScan:       return "rectangle.inset.filled"
        case .functionScan, .tableFuncScan:
            return "function"
        case .modifyTable:        return "square.and.pencil"
        case .unique:             return "line.3.horizontal.decrease"
        case .result:             return "checkmark.circle"
        default:                  return "circle.grid.cross"
        }
    }

    // MARK: - Typography (palette-independent)

    static let cardTitle = Font.system(size: 12.5, weight: .semibold, design: .default)
    static let cardSubtitle = Font.system(size: 11, weight: .regular, design: .monospaced)
    static let cardMetric = Font.system(size: 10.5, weight: .medium, design: .monospaced)
    static let badge = Font.system(size: 9.5, weight: .bold, design: .rounded)
    static let mono = Font.system(size: 12, design: .monospaced)
}

extension HexColor {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

extension Severity {
    /// `Model` cannot see `Severity`, so `Palette` has a parallel enum and this
    /// is the single place the two are tied together. A test asserts the cases
    /// stay in step.
    var paletteLevel: SeverityLevel {
        switch self {
        case .info:     return .info
        case .low:      return .low
        case .moderate: return .moderate
        case .high:     return .high
        case .critical: return .critical
        }
    }
}

// MARK: - Environment

extension EnvironmentValues {
    @Entry var theme = Theme()
}
