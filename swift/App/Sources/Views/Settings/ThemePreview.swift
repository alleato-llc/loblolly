import SwiftUI
import LoblollyEngine

/// A miniature of the whole window, rendered in a given theme.
///
/// Takes its `Theme` explicitly rather than from the environment so it can show
/// a palette the app is not currently using — which is the point of a preview.
///
/// It stands in for all three panes because that is where the derived colours
/// actually get exercised: the heat ramp on the canvas, the severity ramp on a
/// card, and the syntax colours in the editor. A row of plain swatches would
/// not show whether a palette's greens collapse into each other.
struct ThemePreview: View {
    let theme: Theme

    var body: some View {
        HStack(spacing: 0) {
            editorPane
            Divider().overlay(theme.separator)
            canvasPane
            Divider().overlay(theme.separator)
            analysisPane
        }
        .background(theme.canvasBase)
    }

    // MARK: Editor

    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 3) {
            paneLabel("QUERY")
            syntaxLine([("SELECT", .keyword), (" p.name,", .identifier)])
            syntaxLine([("FROM", .keyword), (" shop.products", .identifier)])
            syntaxLine([("WHERE", .keyword), (" status", .identifier),
                        (" = ", .op), ("'live'", .string)])
            syntaxLine([("LIMIT", .keyword), (" 20", .number)])
            syntaxLine([("-- a comment", .comment)])
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 128, alignment: .leading)
        .background(theme.panel)
    }

    private func syntaxLine(_ parts: [(String, SQLToken.Kind)]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                Text(part.0)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(colour(for: part.1))
            }
        }
    }

    private func colour(for kind: SQLToken.Kind) -> Color {
        theme.syntaxColor(for: kind).map(Color.init) ?? theme.textPrimary
    }

    // MARK: Canvas

    private var canvasPane: some View {
        VStack(spacing: 7) {
            // Three cards spanning the heat ramp, the middle one carrying a
            // severity glow the way a flagged node does.
            miniCard(impact: 0.08, severity: nil, title: "Limit")
            miniCard(impact: 0.55, severity: .moderate, title: "Hash Join")
            miniCard(impact: 1.0, severity: .critical, title: "Seq Scan")
            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(maxWidth: .infinity)
    }

    private func miniCard(impact: Double, severity: Severity?, title: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(theme.heat(impact))
                .frame(width: 3, height: 20)
            Text(title)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: 0)
            if let severity {
                Circle()
                    .fill(theme.color(for: severity))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5).fill(theme.cardFillRaised))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(
                    severity.map { theme.color(for: $0).opacity(0.8) } ?? theme.separator,
                    lineWidth: severity == nil ? 0.5 : 1))
        .shadow(color: .black.opacity(theme.palette.isDark ? 0.5 : 0.15),
                radius: 3 + 4 * impact, y: 1 + 2 * impact)
    }

    // MARK: Analysis

    private var analysisPane: some View {
        VStack(alignment: .leading, spacing: 5) {
            paneLabel("ANALYSIS")

            Text("Query completed in 137 ms")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(theme.textPrimary)

            // The full severity ramp: the quickest way to see two levels
            // collapsing into one on an unusual palette.
            HStack(spacing: 3) {
                ForEach(Severity.allCases, id: \.self) { severity in
                    Capsule()
                        .fill(theme.color(for: severity))
                        .frame(height: 5)
                }
            }

            ForEach(Array([0.95, 0.6, 0.25].enumerated()), id: \.offset) { _, share in
                breakdownBar(share)
            }

            Text("share of measured work")
                .font(.system(size: 7.5))
                .foregroundStyle(theme.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 132, alignment: .leading)
        .background(theme.panel)
    }

    private func breakdownBar(_ share: Double) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(theme.panelAlt)
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.heat(share).opacity(0.55))
                    .frame(width: geometry.size.width * share)
                Text("\(Int(share * 100))%")
                    .font(.system(size: 7, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.leading, 4)
            }
        }
        .frame(height: 12)
    }

    private func paneLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(theme.textTertiary)
    }
}
