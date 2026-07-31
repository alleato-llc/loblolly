import SwiftUI
import LoblollyEngine

/// Appearance and theme selection, with a live miniature of the app.
///
/// Every change applies immediately — there is no Apply button, because
/// watching the real window change *is* the preview. The miniature below is
/// for the case where Settings covers the window, and for comparing the
/// appearance you are not currently in.
struct ThemeSettingsView: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var themeManager = themeManager

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                appearance(themeManager: themeManager)
                pickers(themeManager: themeManager)
                previewSection
                customThemes
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Appearance

    private func appearance(themeManager: ThemeManager) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Appearance")
            Picker("", selection: Bindable(themeManager).mode) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(themeManager.mode == .system
                 ? "Follows macOS, switching between your two themes below."
                 : "Pinned to \(themeManager.mode.label.lowercased()), whatever macOS is set to.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
        }
    }

    // MARK: Theme pickers

    private func pickers(themeManager: ThemeManager) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Themes")

            themePicker(
                title: "Light",
                options: themeManager.lightOptions,
                selection: Bindable(themeManager).lightThemeName,
                isActive: !themeManager.resolvedIsDark)

            themePicker(
                title: "Dark",
                options: themeManager.darkOptions,
                selection: Bindable(themeManager).darkThemeName,
                isActive: themeManager.resolvedIsDark)
        }
    }

    private func themePicker(
        title: String,
        options: [Palette],
        selection: Binding<String>,
        isActive: Bool
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? theme.textPrimary : theme.textSecondary)
                .frame(width: 46, alignment: .leading)

            Picker("", selection: selection) {
                ForEach(options) { palette in
                    Text(palette.name).tag(palette.name)
                }
            }
            .labelsHidden()

            // Swatches make the list scannable without opening it.
            if let palette = options.first(where: { $0.name == selection.wrappedValue }) {
                swatches(palette)
            }

            if isActive {
                Text("in use")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }
        }
    }

    private func swatches(_ palette: Palette) -> some View {
        HStack(spacing: 2) {
            ForEach(Array([
                palette.bg, palette.surface, palette.accent,
                palette.success, palette.warn, palette.danger,
            ].enumerated()), id: \.offset) { _, colour in
                RoundedRectangle(cornerRadius: 2)
                    .fill(colour.color)
                    .frame(width: 11, height: 14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(theme.separator, lineWidth: 0.5))
            }
        }
    }

    // MARK: Preview

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Preview")
            ThemePreview(theme: theme)
                .frame(height: 210)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(theme.separator, lineWidth: 0.5))
        }
    }

    // MARK: Custom themes

    private var customThemes: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Custom themes")
            Text("Drop a JSON theme into the folder below and relaunch. "
                 + "The file's own `isDark` decides which list it joins.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Reveal Themes Folder") { themeManager.revealUserThemesFolder() }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(theme.textTertiary)
    }
}
