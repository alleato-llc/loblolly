import SwiftUI
import LoblollyEngine

/// One finding, expandable. Shared by the Findings tab and the Node tab.
struct FindingRow: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let finding: Diagnostic
    @State private var isExpanded = false

    private var isLinkedToSelection: Bool {
        model.selectedNodeID.map(finding.affectedNodeIDs.contains) ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { isExpanded.toggle() }
                if let nodeID = finding.nodeID { model.selectedNodeID = nodeID }
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: finding.severity.symbolName)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(theme.color(for: finding.severity))
                        .padding(.top, 1)

                    Text(finding.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if let metric = finding.metric {
                        Text(metric)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                theme.color(for: finding.severity).opacity(0.16),
                                in: Capsule())
                            .foregroundStyle(theme.color(for: finding.severity))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text(finding.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let recommendation = finding.recommendation {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "lightbulb.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(theme.color(for: .moderate))
                                .padding(.top, 2)
                            Text(recommendation)
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let index = finding.suggestedIndex {
                        // Selectable, to be copied.
                        Text(index)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.accent)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(9)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(isLinkedToSelection
                      ? theme.accent.opacity(0.10)
                      : theme.panelAlt.opacity(0.65))
        }
        .overlay(alignment: .leading) {
            // Severity stripe, matching the canvas encoding.
            RoundedRectangle(cornerRadius: 2)
                .fill(theme.color(for: finding.severity))
                .frame(width: 2.5)
                .padding(.vertical, 6)
        }
    }
}
