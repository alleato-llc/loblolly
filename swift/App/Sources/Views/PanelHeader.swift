import SwiftUI

/// The title bar every panel wears: a name, whatever controls that panel needs,
/// and the collapse and maximise buttons.
///
/// Shared so the two buttons are always in the same place. A panel that put
/// them somewhere else would be a panel you have to look for them on.
struct PanelHeader<Accessory: View>: View {
    @Environment(\.theme) private var theme
    @Environment(PanelLayout.self) private var layout

    let panel: Panel
    /// Overrides the panel's own name. The output group renames itself after
    /// whichever tab is showing.
    var title: String?
    @ViewBuilder var accessory: () -> Accessory

    private var isCollapsed: Bool { layout.isCollapsed(panel) }

    var body: some View {
        HStack(spacing: 8) {
            name
            if !isCollapsed { accessory() }
            Spacer(minLength: 4)
            buttons
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        // Double-clicking a title bar toggles it, the way a window does.
        .onTapGesture(count: 2) { toggleCollapse() }
    }

    private var name: some View {
        Button {
            toggleCollapse()
        } label: {
            HStack(spacing: 5) {
                if layout.canCollapse(panel) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                }
                Text(title ?? panel.title)
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(theme.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!layout.canCollapse(panel))
    }

    private var buttons: some View {
        HStack(spacing: 7) {
            if layout.canCollapse(panel) {
                iconButton(
                    isCollapsed ? "chevron.up.square" : "chevron.down.square",
                    help: isCollapsed ? "Show \(panel.title.lowercased())"
                                      : "Collapse \(panel.title.lowercased())",
                    action: toggleCollapse)
            }

            iconButton(
                layout.isMaximised(panel)
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                help: layout.isMaximised(panel)
                    ? "Put this back and bring \(restoreTargetName) forward"
                    : "Swap this with \(layout.primary.title.lowercased())",
                tinted: layout.isMaximised(panel),
                action: { layout.toggleMaximised(maximiseTarget) })
        }
    }

    /// Maximising the panel already in the middle means swapping it back, which
    /// is the same operation applied to whatever it displaced.
    private var maximiseTarget: Panel {
        layout.isMaximised(panel) ? layout.panel(in: panel.home) : panel
    }

    private var restoreTargetName: String {
        layout.panel(in: panel.home).title.lowercased()
    }

    private func iconButton(
        _ symbol: String,
        help: String,
        tinted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(tinted ? theme.accent : theme.textTertiary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func toggleCollapse() {
        guard layout.canCollapse(panel) else { return }
        withAnimation(.easeOut(duration: 0.16)) { layout.toggleCollapsed(panel) }
    }
}

extension PanelHeader where Accessory == EmptyView {
    init(panel: Panel, title: String? = nil) {
        self.init(panel: panel, title: title) { EmptyView() }
    }
}
