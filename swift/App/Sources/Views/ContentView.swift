import SwiftUI
import LoblollyEngine
import LoblollyPostgres

/// Three panes: the query on the left, the plan graph in the middle, the
/// analysis on the right. All three are views onto the same selection, so
/// clicking in any one of them moves the other two.
struct ContentView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(ThemeManager.self) private var themeManager
    @Environment(Preferences.self) private var preferences
    @Environment(PanelLayout.self) private var layout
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

            // The output panel spans the full width rather than sitting in a
            // column: a result set is as wide as its columns make it, and the
            // raw plan is one long document. Neither belongs in a 380pt pane.
            VSplitView {
                panes
                    .frame(minHeight: 320)
                PanelHost(slot: .bottom)
                    .frame(minHeight: 34, idealHeight: 220)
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

    private var panes: some View {
        HSplitView {
            // The middle has layout priority, so it takes all the slack in a
            // wide window. That leaves the side panes at whatever their
            // *minimum* is -- HSplitView does not reliably honour idealWidth
            // here. The minimum therefore has to be a width the pane is
            // actually usable at: below about 380pt, ordinary SQL wraps
            // mid-expression and becomes hard to read.
            //
            // Which panel sits in which slot is `PanelLayout`'s business. The
            // frames belong to the *position* rather than to its occupant, so
            // a maximised breakdown takes the middle's proportions instead of
            // dragging its own along with it.
            VSplitView {
                PanelHost(slot: .leftTop)
                    .frame(minHeight: 34, idealHeight: 420)
                PanelHost(slot: .leftBottom)
                    .frame(minHeight: 34, idealHeight: 260)
            }
            .frame(minWidth: 380, idealWidth: 460, maxWidth: 700)

            PanelHost(slot: .primary)
                .frame(minWidth: 420)
                .layoutPriority(1)

            PanelHost(slot: .right)
                .frame(minWidth: 330, idealWidth: 380, maxWidth: 560)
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

            if model.runState.isRunning {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small)
                    Text("Running")
                }
            } else if preferences.runButtonStyle == .split {
                // Two buttons, so which one you pressed is on the screen rather
                // than in a menu you have to open to check.
                runButton(
                    title: "Explain",
                    icon: "play",
                    analyze: false,
                    shortcut: .init(.return, modifiers: .command),
                    help: "Plan only — the statement is not executed (⌘↩)")
                runButton(
                    title: "Explain Analyze",
                    icon: "play.fill",
                    analyze: true,
                    shortcut: .init(.return, modifiers: [.command, .shift]),
                    help: "Runs the statement, inside a transaction that is "
                        + "rolled back (⇧⌘↩)")
            } else {
                runButton(
                    title: model.options.analyze ? "Run EXPLAIN ANALYZE" : "Run EXPLAIN",
                    icon: model.options.analyze ? "play.fill" : "play",
                    analyze: nil,
                    shortcut: .init(.return, modifiers: .command),
                    help: model.options.analyze
                        ? "Runs the statement and analyzes its plan (⌘↩)"
                        : "Plans the statement without executing it (⌘↩)")
            }
        }
    }

    /// `analyze: nil` means "whatever the options menu says".
    private func runButton(
        title: String,
        icon: String,
        analyze: Bool?,
        shortcut: KeyboardShortcut,
        help: String
    ) -> some View {
        Button {
            Task { await model.runExplain(analyze: analyze, collectingRows: rowLimit) }
        } label: {
            Label(title, systemImage: icon)
        }
        .keyboardShortcut(shortcut)
        .help(help)
    }

    /// Nil when result rows are switched off, which is what tells the model not
    /// to run the statement a second time.
    private var rowLimit: Int? { preferences.rowLimitIfCollecting }
}

/// Controls which options are passed to `EXPLAIN`.
private struct ExplainOptionsMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var model = model

        Menu {
            // With separate buttons, ANALYZE is not an option any more -- it is
            // the button you pressed. Leaving a checkbox for it would make the
            // two disagree.
            if preferences.runButtonStyle == .single {
                Toggle("ANALYZE (executes the query)", isOn: $model.options.analyze)
            }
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
