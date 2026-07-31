import SwiftUI
import LoblollyEngine

// MARK: - Findings

struct FindingsTab: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.findings.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(theme.color(for: .low))
                Text("No findings")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("Nothing in this plan tripped any of the analyzer's rules.")
                    .font(.system(size: 11.5))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(model.findings) { finding in
                    FindingRow(finding: finding)
                }
            }
        }
    }
}
