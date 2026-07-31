import SwiftUI
import LoblollyEngine

// MARK: - Legend

/// Explains the two visual encodings. Without this the colour ramp is just
/// decoration; with it the canvas is readable in a few seconds.
struct CanvasLegend: View {
    @Environment(\.theme) private var theme
    /// Without ANALYZE the heat and edge weights come from estimated cost and
    /// estimated rows, not measurements. The legend has to say which, or it
    /// asserts a precision the plan does not have.
    let hasActuals: Bool
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                    Text("Legend")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(theme.textSecondary)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    heatRow
                    labelled("Glow + border", "a finding on this node")
                    labelled(
                        "Edge thickness",
                        hasActuals
                            ? "rows flowing between nodes"
                            : "estimated rows between nodes")
                    labelled("Blurred", "off the selected data path")
                    if !hasActuals {
                        labelled(
                            "Estimates only",
                            "run with ANALYZE for measured times")
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(theme.separator, lineWidth: 0.5))
    }

    private var heatRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            LinearGradient(
                colors: (0...10).map { theme.heat(Double($0) / 10) },
                startPoint: .leading,
                endPoint: .trailing)
                .frame(width: 150, height: 5)
                .clipShape(Capsule())
            HStack {
                Text("cheap")
                Spacer()
                Text(hasActuals ? "most of the runtime" : "most of the cost")
            }
            .frame(width: 150)
            .font(.system(size: 9))
            .foregroundStyle(theme.textTertiary)
        }
    }

    private func labelled(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
            Text(detail)
                .font(.system(size: 9.5))
                .foregroundStyle(theme.textTertiary)
        }
    }
}
