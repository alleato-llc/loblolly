import SwiftUI
import LoblollyEngine

// MARK: - Empty state

struct EmptyPlanView: View {
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(theme.textTertiary)
            Text("No plan yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
            Text("Write a query and press ⌘↩ to run EXPLAIN,\nor paste a plan with ⇧⌘V.")
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.textTertiary)
        }
    }
}
