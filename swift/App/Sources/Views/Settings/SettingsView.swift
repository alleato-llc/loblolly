import SwiftUI
import LoblollyEngine
import LoblollyPostgres

/// The Settings window.
///
/// The connection form is also presented on its own as a sheet from the
/// toolbar, so it stays a separate view rather than being inlined here.
struct SettingsView: View {
    var body: some View {
        TabView {
            ConnectionSettingsView()
                .tabItem { Label("Connection", systemImage: "server.rack") }

            RunSettingsView()
                .tabItem { Label("Running", systemImage: "play.circle") }

            RulesSettingsView()
                .tabItem { Label("Rules", systemImage: "checklist") }

            ThemeSettingsView()
                .tabItem { Label("Theme", systemImage: "paintpalette") }

            InspectorSettingsView()
                .tabItem { Label("Inspector", systemImage: "sidebar.right") }
        }
        .frame(width: 560, height: 620)
    }
}
