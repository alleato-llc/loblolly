import SwiftUI
import LoblollyEngine

/// Three panes: the query on the left, the plan graph in the middle, the
/// analysis on the right. All three are views onto the same selection, so
/// clicking in any one of them moves the other two.
struct ContentView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(ThemeManager.self) private var themeManager
    /// Feeds `ThemeManager` the system appearance so "System" mode has
    /// something to resolve against. Reading it here beats observing
    /// `NSApp.effectiveAppearance` directly: SwiftUI already tracks it and
    /// invalidates the view when macOS switches.
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var isShowingConnection = false
    @State private var isShowingGlossary = false
    @State private var isShowingWalkthrough = false

    var body: some View {
        VStack(spacing: 0) {
            if case .failed(let message) = model.runState {
                ErrorBanner(message: message) { model.clearError() }
            }

            HSplitView {
                // The canvas has layout priority, so it takes all the slack in
                // a wide window. That leaves the side panes at whatever their
                // *minimum* is -- HSplitView does not reliably honour
                // idealWidth here. The minimum therefore has to be a width the
                // pane is actually usable at: below about 380pt, ordinary SQL
                // wraps mid-expression and becomes hard to read.
                // The query and the breakdown are two views of the same plan,
                // so they share a column and a draggable divider rather than
                // competing for the window's width.
                VSplitView {
                    QueryPane()
                        .frame(minHeight: 160, idealHeight: 420)
                    BreakdownPane()
                        .frame(minHeight: 34, idealHeight: 260)
                }
                .frame(minWidth: 380, idealWidth: 460, maxWidth: 700)

                PlanCanvasView()
                    .frame(minWidth: 420)
                    .layoutPriority(1)

                InspectorPane()
                    .frame(minWidth: 330, idealWidth: 380, maxWidth: 560)
            }
        }
        .background(theme.canvasBase)
        .toolbar { toolbarContent }
        .sheet(isPresented: $isShowingConnection) {
            ConnectionSettingsView()
                .environment(model)
                .frame(width: 460)
        }
        .sheet(isPresented: $isShowingGlossary) { GlossaryView() }
        .sheet(isPresented: $isShowingWalkthrough) { WalkthroughView() }
        // Shown once, and only when the window first appears. Dismissing it any
        // way -- Skip, Get Started, or closing the sheet -- marks it seen.
        .onAppear {
            themeManager.systemPrefersDark = systemColorScheme == .dark
            themeManager.applyAppearance()
            if !Walkthrough.hasBeenSeen { isShowingWalkthrough = true }
        }
        .onChange(of: systemColorScheme) { _, scheme in
            themeManager.systemPrefersDark = scheme == .dark
        }
        .onReceive(NotificationCenter.default.publisher(for: .showWalkthrough)) { _ in
            isShowingWalkthrough = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .showGlossary)) { _ in
            isShowingGlossary = true
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                isShowingConnection = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.serverInfo == nil
                              ? theme.textTertiary
                              : theme.color(for: .low))
                        .frame(width: 6, height: 6)
                    Text(model.settings.displayTarget)
                        .font(.system(size: 11, design: .monospaced))
                }
            }
            .help("Connection settings")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            ExplainOptionsMenu()

            Button {
                Task { await model.runExplain() }
            } label: {
                if model.runState.isRunning {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("Running")
                    }
                } else {
                    Label(
                        model.options.analyze ? "Run EXPLAIN ANALYZE" : "Run EXPLAIN",
                        systemImage: "play.fill")
                }
            }
            .disabled(model.runState.isRunning)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Run the query and analyze its plan (⌘↩)")
        }
    }
}

/// Controls which options are passed to `EXPLAIN`.
private struct ExplainOptionsMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Menu {
            Toggle("ANALYZE (executes the query)", isOn: $model.options.analyze)
            Toggle("BUFFERS", isOn: $model.options.buffers)
            Toggle("VERBOSE", isOn: $model.options.verbose)
            Toggle("COSTS", isOn: $model.options.costs)
            Toggle("SETTINGS", isOn: $model.options.settings)
            Toggle("TIMING", isOn: $model.options.timing)
                .disabled(!model.options.analyze)
            Toggle("WAL", isOn: $model.options.wal)
                .disabled(!model.options.analyze)

            Divider()
            Text("EXPLAIN (\(model.options.clause))")
        } label: {
            Label("Options", systemImage: "slider.horizontal.3")
        }
        .help("EXPLAIN options")
    }
}

/// Menu commands live in the `App` scene but the sheets they open belong to the
/// window, so they are bridged by notification rather than by shared state.
extension Notification.Name {
    static let showWalkthrough = Notification.Name("dev.loblolly.showWalkthrough")
    static let showGlossary = Notification.Name("dev.loblolly.showGlossary")
}

/// Failure banner. Errors here are usually the server's own message, which is
/// almost always the most useful thing to show verbatim.
private struct ErrorBanner: View {
    @Environment(\.theme) private var theme
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(theme.color(for: .critical))
            Text(message)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(theme.textTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color(for: .critical).opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}
