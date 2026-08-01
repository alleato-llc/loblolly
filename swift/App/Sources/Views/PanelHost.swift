import SwiftUI

/// Draws whichever panel currently occupies a slot.
///
/// The window's shape is fixed and the contents move between its parts, so the
/// layout is written once here rather than once per arrangement. Adding a
/// panel means adding a case, not another branch in `ContentView`.
struct PanelHost: View {
    let slot: PanelSlot
    @Environment(PanelLayout.self) private var layout

    var body: some View {
        switch layout.panel(in: slot) {
        case .query:     QueryPane()
        case .breakdown: BreakdownPane()
        case .canvas:    CanvasPanel()
        case .inspector: InspectorPane()
        case .output:    ResultsPane()
        }
    }
}

/// The plan graph with a title bar.
///
/// The canvas had no header while it was permanently the middle panel. Now
/// that it can be swapped into a side slot it needs the same collapse and
/// maximise controls as everything else -- otherwise the one panel you cannot
/// put back is the one you displaced.
private struct CanvasPanel: View {
    @Environment(\.theme) private var theme
    @Environment(PanelLayout.self) private var layout

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(panel: .canvas)
            if !layout.isCollapsed(.canvas) {
                Divider()
                PlanCanvasView()
            }
        }
        .background(theme.panel)
    }
}
