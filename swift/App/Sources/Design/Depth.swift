import SwiftUI
import LoblollyEngine

/// How prominent a node should be right now, given what the user is looking at.
enum NodeFocus: Sendable, Hashable {
    /// Nothing is selected; every node is shown at its natural weight.
    case neutral
    /// This node is selected.
    case selected
    /// On the path between the root and the selection.
    case related
    /// Off the selected path — pushed back so the path stands out.
    case receded
}

/// The physical treatment of a node card: elevation, shadow, glow and focus.
///
/// The whole point of the canvas is that severity and cost are legible before
/// you read a single word, so those two quantities are mapped to depth rather
/// than to yet another badge:
///
/// * **Elevation** — expensive and problematic nodes cast longer, softer
///   shadows, so they literally sit above the plane of the plan. A cheap,
///   healthy node is nearly flush with the canvas.
/// * **Glow** — only nodes at moderate severity or worse emit light, so
///   problems are visible in peripheral vision.
/// * **Recession** — selecting a node blurs and fades everything off its
///   ancestry path, turning the plan into a depth-of-field image where the
///   in-focus plane is the data path you care about.
struct DepthStyle: Sendable, Hashable {
    var elevation: Double
    var shadowRadius: CGFloat
    var shadowOffsetY: CGFloat
    var shadowOpacity: Double
    var glowRadius: CGFloat
    var glowOpacity: Double
    var borderWidth: CGFloat
    var scale: CGFloat
    var blur: CGFloat
    var contentOpacity: Double
    var saturation: Double

    /// - Parameters:
    ///   - impact: The node's share of runtime (or cost), 0...1.
    ///   - severity: The worst finding attached to this node.
    ///   - focus: The node's relationship to the current selection.
    ///   - hovered: Whether the pointer is over the card.
    static func make(
        impact: Double,
        severity: Severity?,
        focus: NodeFocus,
        hovered: Bool
    ) -> DepthStyle {
        let clampedImpact = min(max(impact, 0), 1)

        // A node earns height from doing a lot of work *or* from being broken.
        // Weighting impact higher keeps the canvas honest: a critical finding
        // on a node that costs 0.1% of runtime should not tower over the node
        // burning half the query.
        let severityWeight: Double
        switch severity {
        case .critical: severityWeight = 1.0
        case .high:     severityWeight = 0.75
        case .moderate: severityWeight = 0.5
        case .low:      severityWeight = 0.25
        case .info:     severityWeight = 0.1
        case nil:       severityWeight = 0
        }

        // Impact is heavily skewed -- one node often holds most of the runtime.
        // A square root spreads the low end out so mid-weight nodes are still
        // distinguishable from flat ones.
        let shapedImpact = sqrt(clampedImpact)
        var elevation = 0.62 * shapedImpact + 0.38 * severityWeight

        var blur: CGFloat = 0
        var contentOpacity: Double = 1
        var saturation: Double = 1
        var borderWidth: CGFloat = severity == nil ? 1 : 1.5

        switch focus {
        case .neutral:
            break
        case .selected:
            elevation = min(1, elevation + 0.25)
            borderWidth = 2.5
        case .related:
            elevation = min(1, elevation + 0.08)
        case .receded:
            // Pushed behind the focal plane: desaturated, dimmed, softened.
            elevation *= 0.3
            blur = 1.6
            contentOpacity = 0.4
            saturation = 0.35
        }

        if hovered, focus != .receded {
            elevation = min(1, elevation + 0.12)
        }

        let glowOpacity: Double
        let glowRadius: CGFloat
        if let severity, severity >= .moderate, focus != .receded {
            glowOpacity = 0.22 + 0.38 * severityWeight
            glowRadius = 10 + 22 * severityWeight
        } else {
            glowOpacity = 0
            glowRadius = 0
        }

        return DepthStyle(
            elevation: elevation,
            shadowRadius: 3 + 24 * elevation,
            shadowOffsetY: 1 + 11 * elevation,
            shadowOpacity: (0.16 + 0.34 * elevation) * contentOpacity,
            glowRadius: glowRadius,
            glowOpacity: glowOpacity,
            borderWidth: borderWidth,
            scale: 1 + 0.035 * elevation + (hovered && focus != .receded ? 0.015 : 0),
            blur: blur,
            contentOpacity: contentOpacity,
            saturation: saturation)
    }
}

/// Visual weight of an edge between two nodes.
///
/// Edge thickness encodes how many rows flowed along it, on a log scale --
/// linear thickness would make a 1.2M-row edge a thousand times fatter than a
/// 1k-row edge and unreadable. A thick edge into a node is the visual signal
/// for "this is where the volume is".
struct EdgeStyle: Sendable, Hashable {
    var width: CGFloat
    var opacity: Double

    /// - Parameters:
    ///   - rows: Rows that flowed along this edge.
    ///   - maxRows: The largest row count anywhere in the plan.
    static func make(rows: Double?, maxRows: Double, receded: Bool) -> EdgeStyle {
        guard let rows, rows > 0, maxRows > 0 else {
            return EdgeStyle(width: 1.2, opacity: receded ? 0.15 : 0.45)
        }
        // log1p keeps zero-row edges at zero weight instead of -infinity.
        let normalized = log1p(rows) / log1p(maxRows)
        let width = 1.2 + 5.5 * min(max(normalized, 0), 1)
        return EdgeStyle(
            width: width,
            opacity: receded ? 0.14 : (0.4 + 0.35 * normalized))
    }
}
