import SwiftUI
import LoblollyEngine
import LoblollyPostgres

/// Connection editor, shown as a sheet from the toolbar and as the Settings
/// scene.
struct ConnectionSettingsView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Server") {
                    TextField("Name", text: $model.settings.name)
                    TextField("Host", text: $model.settings.host)
                    TextField("Port", value: $model.settings.port, format: .number.grouping(.never))
                    TextField("Database", text: $model.settings.database)
                    TextField("User", text: $model.settings.username)
                    SecureField("Password", text: $model.password)
                        .onSubmit { model.savePassword() }
                }

                Section("Session") {
                    Picker("TLS", selection: $model.settings.tlsMode) {
                        ForEach(TLSMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Text(model.settings.tlsMode.detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textTertiary)

                    TextField("search_path", text: $model.settings.searchPath)
                    TextField("Run as role", text: $model.settings.roleEntry)
                    TextField(
                        "Settings", value: $model.settings.sessionSettingsEntry,
                        format: SessionSettingsFormat(),
                        prompt: Text("app.tenant=7, app.user=3"))
                    TextField(
                        "Statement timeout (s)",
                        value: $model.settings.statementTimeoutSeconds,
                        format: .number.grouping(.never))
                }

                Section("Help") {
                    LabeledContent("Introduction") {
                        Button("Show Again") {
                            Walkthrough.reset()
                            NotificationCenter.default.post(
                                name: .showWalkthrough, object: nil)
                            dismiss()
                        }
                    }
                    LabeledContent("Node types") {
                        Button("Open Glossary") {
                            NotificationCenter.default.post(
                                name: .showGlossary, object: nil)
                            dismiss()
                        }
                    }
                }

                if let info = model.serverInfo {
                    Section("Connected") {
                        LabeledContent("Version", value: info.shortVersion)
                        LabeledContent("Database", value: info.currentDatabase)
                        LabeledContent("User", value: info.currentUser)
                        LabeledContent("work_mem", value: info.workMem)
                        LabeledContent("shared_buffers", value: info.sharedBuffers)
                        if !info.trackIOTiming {
                            Label(
                                "track_io_timing is off — EXPLAIN will not report I/O timings.",
                                systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.color(for: .moderate))
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Test Connection") {
                    model.savePassword()
                    Task { await model.testConnection() }
                }
                .disabled(model.runState.isRunning)

                if model.runState.isRunning {
                    ProgressView().controlSize(.small)
                }

                Spacer()

                Button("Done") {
                    model.savePassword()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
    }
}
