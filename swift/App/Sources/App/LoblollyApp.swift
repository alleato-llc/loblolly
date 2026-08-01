import SwiftUI
import LoblollyEngine

@main
struct LoblollyApp: App {
    @State private var model = AppModel()
    @State private var themeManager = ThemeManager()
    @State private var inspector = InspectorPreferences()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .environment(themeManager)
                .environment(inspector)
                .environment(\.theme, themeManager.current)
                // Must stay at or above the sum of the three panes' minimum
                // widths (380 + 420 + 330) or the split view fights the window.
                .frame(minWidth: 1_180, minHeight: 720)
                .task { await runLaunchHooks() }
        }
        .defaultSize(width: 1_600, height: 1_000)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandMenu("Plan") {
                Button("Run EXPLAIN") {
                    Task { await model.runExplain() }
                }
                .keyboardShortcut(.return, modifiers: .command)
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
                .environment(inspector)
                .environment(\.theme, themeManager.current)
        }
    }

    /// Launch-time hooks driven by the environment, used for demos and for
    /// automated checks that cannot drive the UI.
    ///
    /// * `LOBLOLLY_DEMO_PLAN=<name>` loads a bundled plan from `Samples/`,
    ///   which shows the whole interface with no database at all.
    /// * `LOBLOLLY_AUTORUN=1` runs the current query on launch.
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
            await model.runExplain()
        }

        if let raw = environment["LOBLOLLY_SELECT"], let id = Int(raw) {
            model.selectedNodeID = id
        }
    }
}
