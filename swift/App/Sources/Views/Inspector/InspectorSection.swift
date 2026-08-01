import SwiftUI

/// A titled, collapsible block in the inspector.
///
/// Every section in the pane is one of these, including the ones that used to
/// be plain headers, so folding away the parts you do not care about works the
/// same everywhere. State lives in `InspectorPreferences` keyed by `id`, which
/// means it survives changing the selected node -- collapsing "Data access" is
/// a standing preference, not a comment on one node.
struct InspectorSection<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(InspectorPreferences.self) private var preferences

    let title: String
    /// Stable identity for the collapse state. Defaults to the title, which is
    /// right for every section whose title is fixed; a section whose title
    /// carries a count needs to pass one explicitly or it would be treated as
    /// a different section every time the count changed.
    var id: String?
    /// Shown after the title, greyed -- a count, usually.
    var badge: String?
    /// Whether this section starts shut. True for the long raw dumps, which are
    /// reference material rather than something to read every time.
    var startsCollapsed: Bool = false
    @ViewBuilder var content: () -> Content

    private var key: String { id ?? title }
    private var isCollapsed: Bool {
        preferences.isCollapsed(key, byDefault: startsCollapsed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if !isCollapsed {
                content()
            }
        }
    }

    private var header: some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) {
                preferences.toggle(key, defaultCollapsed: startsCollapsed)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 7.5, weight: .bold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .foregroundStyle(theme.textTertiary)

                Text(title.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.textTertiary)

                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.textTertiary)
                }

                Spacer(minLength: 0)
            }
            // The whole width is the target, not just the words: a 9pt label is
            // a small thing to ask someone to hit.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isCollapsed ? "Show \(title)" : "Hide \(title)")
    }
}
