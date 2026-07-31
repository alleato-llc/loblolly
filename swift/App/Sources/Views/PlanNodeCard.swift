import SwiftUI
import LoblollyEngine

/// A single node on the canvas.
///
/// Two independent things are encoded visually, deliberately kept separate so
/// they cannot be confused:
///
/// * **The heat stripe** down the left edge says how much of the query's time
///   this node consumed. Cool blue is cheap; red is where the query lives.
/// * **The border and glow** say whether anything is *wrong* here. A node can
///   be expensive and fine (a big scan that has to happen), or cheap and
///   broken (a 500x row misestimate that wrecks the plan above it).
///
/// Elevation combines both, so the eye lands on nodes that are expensive,
/// broken, or ideally neither.
struct PlanNodeCard: View {
    @Environment(\.theme) private var theme
    let node: PlanNode
    let impact: Double
    let severity: Severity?
    let focus: NodeFocus
    let isHovered: Bool
    let hasActuals: Bool
    /// The analysis layer's verdict on this node's row estimate: `nil` means
    /// no badge. The card colours by this rather than comparing factors, so it
    /// can never disagree with the findings list about what counts as bad.
    let estimateSeverity: Severity?
    /// Tooltips for the card's two figures and its estimate badge, keyed by
    /// metric. Supplied by the canvas from `MetricGuide` so the card and the
    /// inspector never explain the same number differently.
    let tooltips: [MetricKind: String]

    private var style: DepthStyle {
        DepthStyle.make(
            impact: impact, severity: severity, focus: focus, hovered: isHovered)
    }

    private var accentColor: Color {
        severity.map { theme.color(for: $0) } ?? theme.separator
    }

    var body: some View {
        let style = self.style

        ZStack {
            // Glow sits behind everything and is the only thing that reads at
            // a distance, so it is reserved for real problems.
            if style.glowOpacity > 0, let severity {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(theme.glow(for: severity))
                    .blur(radius: style.glowRadius)
                    .opacity(style.glowOpacity)
                    .padding(-3)
            }

            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardFill(style))
                .overlay(alignment: .leading) { heatStripe }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: style.borderWidth)
                }
                .shadow(
                    color: .black.opacity(style.shadowOpacity),
                    radius: style.shadowRadius,
                    x: 0,
                    y: style.shadowOffsetY)

            content
        }
        .scaleEffect(style.scale)
        .blur(radius: style.blur)
        .saturation(style.saturation)
        .opacity(style.contentOpacity)
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: focus)
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }

    // MARK: - Pieces

    private func cardFill(_ style: DepthStyle) -> LinearGradient {
        // A raised card catches more light at the top. Subtle, but it is what
        // sells the elevation as physical rather than decorative.
        LinearGradient(
            colors: [
                theme.cardFillRaised.opacity(0.6 + 0.4 * style.elevation),
                theme.cardFill,
            ],
            startPoint: .top,
            endPoint: .bottom)
    }

    private var borderColor: Color {
        switch focus {
        case .selected: return theme.accent
        default:        return accentColor.opacity(severity == nil ? 0.45 : 0.85)
        }
    }

    /// Left-edge bar whose colour is the node's share of runtime.
    private var heatStripe: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: 12,
            bottomLeadingRadius: 12,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous)
            .fill(theme.heat(impact))
            .frame(width: 5)
            .opacity(0.35 + 0.65 * min(1, sqrt(impact) * 1.4))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: Theme.symbol(for: node.kind))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.heat(impact))
                    .frame(width: 14)

                Text(node.title)
                    .font(Theme.cardTitle)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                if let severity, severity >= .moderate {
                    Image(systemName: severity.symbolName)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.color(for: severity))
                }
            }

            Text(node.subject ?? " ")
                .font(Theme.cardSubtitle)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(node.subject == nil ? 0 : 1)

            Spacer(minLength: 0)

            metricsRow
            impactBar
        }
        .padding(.leading, 13)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
    }

    private var metricsRow: some View {
        HStack(spacing: 8) {
            if hasActuals {
                metric(
                    icon: "clock",
                    value: Fmt.duration(node.metrics.exclusiveTime),
                    tint: theme.heat(impact),
                    kind: .selfTime)
                metric(
                    icon: "arrow.right",
                    value: Fmt.rows(node.metrics.totalActualRows),
                    tint: theme.textSecondary,
                    kind: MetricGuide.rowsMetricForCard(node))
            } else {
                metric(
                    icon: "gauge.medium",
                    value: Fmt.rows(node.metrics.totalCost),
                    tint: theme.heat(impact),
                    kind: .estimatedCost)
                metric(
                    icon: "arrow.right",
                    value: Fmt.rows(node.metrics.planRows),
                    tint: theme.textSecondary,
                    kind: .estimatedRows)
            }

            Spacer(minLength: 0)

            estimateBadge
        }
    }

    private func metric(
        icon: String,
        value: String,
        tint: Color,
        kind: MetricKind
    ) -> some View {
        HStack(spacing: 2.5) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .semibold))
            Text(value)
                .font(Theme.cardMetric)
        }
        .foregroundStyle(tint)
        .contentShape(Rectangle())
        .help(tooltips[kind] ?? "")
    }

    /// Row-estimate error, shown only when it is large enough to matter. This
    /// is the single most diagnostic number on the card: a plan built on a bad
    /// estimate is wrong everywhere above the node that produced it.
    @ViewBuilder
    private var estimateBadge: some View {
        if let severity = estimateSeverity, let factor = node.metrics.estimationFactor {
            let low = node.metrics.estimateWasLow
            HStack(spacing: 1.5) {
                Image(systemName: low ? "arrow.up.right" : "arrow.down.right")
                    .font(.system(size: 7.5, weight: .black))
                Text(Fmt.factor(factor))
                    .font(Theme.badge)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background { Capsule().fill(theme.color(for: severity).opacity(0.18)) }
            .foregroundStyle(theme.color(for: severity))
            .help(tooltips[.estimateError] ?? "")
        }
    }

    /// Thin bar across the bottom showing this node's share of runtime, so
    /// relative cost is comparable across cards without reading any numbers.
    private var impactBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(theme.separator.opacity(0.5))
                Capsule()
                    .fill(theme.heat(impact))
                    .frame(width: max(2, geometry.size.width * min(1, impact)))
            }
        }
        .frame(height: 3)
    }
}
