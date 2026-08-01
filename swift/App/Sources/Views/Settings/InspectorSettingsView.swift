import SwiftUI

/// Preferences for the right-hand pane: how node explanations are presented,
/// and a way back out of a pane you have folded into nothing.
struct InspectorSettingsView: View {
    @Environment(InspectorPreferences.self) private var preferences
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var preferences = preferences

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                helpText(preferences: preferences)
                sections
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func helpText(preferences: InspectorPreferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Node explanations")

            Picker("", selection: Bindable(preferences).helpPresentation) {
                ForEach(HelpPresentation.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(preferences.helpPresentation.detail)
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            example
        }
    }

    /// A miniature of the two arrangements, because the difference is a layout
    /// difference and a sentence describing it is doing more work than a
    /// picture needs to.
    private var example: some View {
        HStack(alignment: .top, spacing: 10) {
            miniature(isInline: false)
            miniature(isInline: true)
        }
        .padding(.top, 4)
    }

    private func miniature(isInline: Bool) -> some View {
        let isSelected = (preferences.helpPresentation == .inline) == isInline

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("Hash Join")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 0)
                if !isInline {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 8))
                        .foregroundStyle(theme.accent)
                }
            }

            if isInline {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 5, weight: .bold))
                    Text("WHAT THIS NODE DOES")
                        .font(.system(size: 6, weight: .bold))
                }
                .foregroundStyle(theme.textTertiary)

                ForEach(0..<2, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(theme.textTertiary.opacity(0.45))
                        .frame(height: 3)
                }
            }

            Text("WHAT THE PLANNER PREDICTED")
                .font(.system(size: 6, weight: .bold))
                .foregroundStyle(theme.textTertiary)
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(theme.textTertiary.opacity(0.25))
                    .frame(height: 3)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(theme.panelAlt, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isSelected ? theme.accent : .clear, lineWidth: 1.5)
        }
        .opacity(isSelected ? 1 : 0.55)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Sections")

            Text("Every section in the pane collapses when you click its title, "
                 + "and stays that way as you move between nodes.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Reset Collapsed Sections") { preferences.resetSections() }
                .disabled(!preferences.hasCustomisedSections)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(theme.textTertiary)
    }
}
