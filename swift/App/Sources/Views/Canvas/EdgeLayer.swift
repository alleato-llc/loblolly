import SwiftUI
import LoblollyEngine

// MARK: - Edges

/// Draws every parent-child connection in one `Canvas` pass.
///
/// Edges are drawn as vertical S-curves rather than straight lines so that
/// siblings entering the same parent stay visually separable where they
/// converge.
struct EdgeLayer: View {
    @Environment(\.theme) private var theme
    let layout: PlanLayout
    let focusFor: (Int) -> NodeFocus
    let impactFor: (Int) -> Double
    let showsLabels: Bool

    var body: some View {
        Canvas { context, _ in
            for edge in layout.edges {
                let childFocus = focusFor(edge.childID)
                let parentFocus = focusFor(edge.parentID)
                // An edge is only in focus if both ends are.
                let receded = childFocus == .receded || parentFocus == .receded

                let style = EdgeStyle.make(
                    rows: edge.rows, maxRows: layout.maxEdgeRows, receded: receded)

                let path = curve(from: edge.start, to: edge.end)
                let tint = theme.heat(impactFor(edge.childID))

                context.stroke(
                    path,
                    with: .color(tint.opacity(style.opacity)),
                    style: StrokeStyle(
                        lineWidth: style.width,
                        lineCap: .round,
                        dash: edge.isSubplan ? [4, 4] : []))

                drawArrowhead(
                    context: context, at: edge.end, tint: tint, opacity: style.opacity,
                    width: style.width)

                if showsLabels, !receded, let rows = edge.rows, rows > 0 {
                    drawRowLabel(context: context, edge: edge, rows: rows)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func curve(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        // `start` is the child's top edge, `end` the parent's bottom edge, so
        // the vertical span is start.y - end.y.
        let span = start.y - end.y
        let bend = span * 0.45
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: start.y - bend),
            control2: CGPoint(x: end.x, y: end.y + bend))
        return path
    }

    private func drawArrowhead(
        context: GraphicsContext,
        at point: CGPoint,
        tint: Color,
        opacity: Double,
        width: CGFloat
    ) {
        let size = 3 + width * 0.8
        var head = Path()
        head.move(to: CGPoint(x: point.x, y: point.y))
        head.addLine(to: CGPoint(x: point.x - size, y: point.y + size * 1.5))
        head.addLine(to: CGPoint(x: point.x + size, y: point.y + size * 1.5))
        head.closeSubpath()
        context.fill(head, with: .color(tint.opacity(min(1, opacity + 0.2))))
    }

    private func drawRowLabel(context: GraphicsContext, edge: LaidOutEdge, rows: Double) {
        let midpoint = CGPoint(
            x: (edge.start.x + edge.end.x) / 2,
            y: (edge.start.y + edge.end.y) / 2)

        let text = Text(Fmt.rows(rows))
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundColor(theme.textSecondary)
        let resolved = context.resolve(text)
        let size = resolved.measure(in: CGSize(width: 200, height: 40))

        let box = CGRect(
            x: midpoint.x - size.width / 2 - 4,
            y: midpoint.y - size.height / 2 - 1.5,
            width: size.width + 8,
            height: size.height + 3)

        context.fill(
            Path(roundedRect: box, cornerRadius: 4),
            with: .color(theme.canvasBase.opacity(0.88)))
        context.draw(resolved, at: midpoint, anchor: .center)
    }
}
