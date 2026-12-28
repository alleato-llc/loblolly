import SwiftUI
import LoblollyEngine

@main
struct LoblollyApp: App {
    @State private var model = AppModel()
    @State private var themeManager = ThemeManager()
    @State private var preferences: Preferences
    @State private var layout = PanelLayout()
    @State private var console: ConsoleModel
    @State private var rules = RulesModel()

    init() {
        // The console's starting mode is a preference, so the preference has to
        // exist before the console does.
        let preferences = Preferences()
        _preferences = State(initialValue: preferences)
        _console = State(initialValue:
            ConsoleModel(defaultMode: preferences.consoleTransactionMode))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .environment(themeManager)
                .environment(preferences)
                .environment(layout)
                .environment(console)
                .environment(rules)
                .environment(\.theme, themeManager.current)
                // Must stay at or above the sum of the three panes' minimum
                // widths (380 + 420 + 330) or the split view fights the window.
                .frame(minWidth: 1_180, minHeight: 720)
                .onChange(of: rules.settings, initial: true) { model.rules = rules.settings }
                // The file may have been changed by hand meanwhile.
                .onReceive(NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification)) { _ in rules.load() }
                .task {
                    // Before any plan, which `onChange` does not promise.
                    model.rules = rules.settings
                    await runLaunchHooks()
                }
        }
        .defaultSize(width: 1_600, height: 1_000)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandMenu("Plan") {
                // Both are always here, whatever the toolbar is set to: the
                // menu is where you look for the thing the buttons are not
                // currently offering.
                Button("Run EXPLAIN") {
                    Task { await model.runExplain(analyze: false) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.runState.isRunning)

                Button("Run EXPLAIN ANALYZE") {
                    Task {
                        await model.runExplain(
                            analyze: true, collectingRows: preferences.rowLimitIfCollecting)
                    }
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(model.runState.isRunning)

                Button("Paste Plan JSON") {
                    if let text = NSPasteboard.general.string(forType: .string) {
                        model.loadPlan(json: text)
                    }
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Divider()

                Button("Clear Selection") {
                    model.selectedNodeID = nil
                }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(model.selectedNodeID == nil)
            }

            CommandMenu("View") {
                // Spelled out rather than a ForEach: a `Commands` builder is
                // not a view builder, and a dynamic collection inside one stops
                // the whole scene from being built -- which shows up as an app
                // that launches with no window at all.
                maximiseButton(.query)
                maximiseButton(.breakdown)
                maximiseButton(.canvas)
                maximiseButton(.inspector)
                maximiseButton(.output)

                Divider()

                Button("Reset Layout") { layout.restoreDefaultLayout() }
                    .disabled(layout.isDefaultLayout)
            }

            CommandGroup(replacing: .help) {
                Button("Node Type Glossary") {
                    NotificationCenter.default.post(name: .showGlossary, object: nil)
                }
                .keyboardShortcut("/", modifiers: [.command, .shift])

                Button("Show Introduction Again") {
                    NotificationCenter.default.post(name: .showWalkthrough, object: nil)
                }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .environment(themeManager)
                .environment(preferences)
                .environment(layout)
                .environment(rules)
                .environment(\.theme, themeManager.current)
        }
    }

    private func maximiseButton(_ panel: Panel) -> some View {
        Button(layout.isMaximised(panel)
               ? "Restore \(panel.title.capitalized)"
               : "Maximise \(panel.title.capitalized)") {
            layout.toggleMaximised(panel)
        }
    }

    /// Launch-time hooks driven by the environment, used for demos and for
    /// automated checks that cannot drive the UI.
    ///
    /// * `LOBLOLLY_DEMO_PLAN=<name>` loads a bundled plan from `Samples/`,
    ///   which shows the whole interface with no database at all.
    /// * `LOBLOLLY_AUTORUN=1` runs the current query on launch, with ANALYZE.
    /// * `LOBLOLLY_DUMP_RESULTS=<path>` writes the collected rows to a file, with
    ///   the findings and what is said about the rules' settings.
    /// * `LOBLOLLY_CONSOLE=<command>` runs one console command at launch,
    ///   which is how the console's own path gets checked without typing.
    /// * `LOBLOLLY_SELECT=<id>` selects a node, so the focus treatment and the
    ///   query highlighting can be captured without driving the mouse.
    private func runLaunchHooks() async {
        let environment = ProcessInfo.processInfo.environment
        if let name = environment["LOBLOLLY_DEMO_PLAN"] {
            let url = Bundle.main.url(
                forResource: name, withExtension: "json", subdirectory: "fixtures/plans")
                ?? Bundle.main.url(forResource: name, withExtension: "json")
            if let url, let json = try? String(contentsOf: url, encoding: .utf8) {
                model.loadPlan(json: json)
            }
        }

        if environment["LOBLOLLY_AUTORUN"] == "1" {
            await model.runExplain(
                analyze: true, collectingRows: preferences.rowLimitIfCollecting)
        }

        if let command = environment["LOBLOLLY_CONSOLE"] {
            await console.run(
                command, settings: model.settings, password: model.password)
        }

        // Writes what came back to a file, for checking the database path
        // without driving the UI -- there is no other way to see whether NULL
        // survived the round trip as NULL. A file rather than stdout because a
        // GUI app launched through `open` has nowhere useful to print to.
        if let path = environment["LOBLOLLY_DUMP_RESULTS"] {
            var lines: [String] = []
            if environment["LOBLOLLY_CONSOLE"] != nil {
                lines.append("CONSOLE-TX\t\(console.transaction) "
                             + "mode=\(console.transactionMode.rawValue)")
            }
            if let entry = console.entries.last {
                switch entry.body {
                case .rows(let rows):
                    lines.append("CONSOLE-COLUMNS\t" + rows.columns.joined(separator: "\t"))
                    for row in rows.rows.prefix(4) {
                        lines.append("CONSOLE-ROW\t"
                                     + row.map { $0 ?? "<null>" }.joined(separator: "\t"))
                    }
                case .status(let message):
                    lines.append("CONSOLE-STATUS\t\(message)")
                case .failure(let message):
                    lines.append("CONSOLE-ERROR\t\(message)")
                case .help:
                    lines.append("CONSOLE-HELP\t\(ConsoleParser.helpLines.count) lines")
                }
            }
            if let result = model.queryResult {
                lines.append("COLUMNS\t" + result.columns.joined(separator: "\t"))
                for row in result.rows.prefix(5) {
                    lines.append("ROW\t" + row.map { $0 ?? "<null>" }.joined(separator: "\t"))
                }
                lines.append("META\trows=\(result.rows.count) "
                             + "truncated=\(result.isTruncated) "
                             + "ms=\(String(format: "%.1f", result.duration))")
            } else {
                lines.append("NORESULT\t\(model.resultAbsence)")
            }
            lines += model.findings.map { "FINDING\t\($0.rule.rawValue)" }
            lines.append("RULES\t\(rules.note ?? "defaults")")
            if case .failed(let message) = model.runState {
                lines.append("ERROR\t\(message)")
            }
            try? lines.joined(separator: "\n").write(
                toFile: path, atomically: true, encoding: .utf8)
        }

        if let raw = environment["LOBLOLLY_SELECT"], let id = Int(raw) {
            model.selectedNodeID = id
        }
    }
}
