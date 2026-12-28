import SwiftUI
import LoblollyEngine

/// Which rules apply, and from where. Saved as each is changed.
struct RulesSettingsView: View {
    @Environment(RulesModel.self) private var rules
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if rules.problem == nil {
                    LimitField(
                        label: "Say nothing about shares of the run on runs shorter than",
                        unit: "ms",
                        requirement: RuleSettings.shortQueryRequirement,
                        value: rules.settings.shortQueryEntry
                    ) { text in
                        change { $0.enterShortQuery(text) }
                    }
                    Divider()
                    ForEach(RuleID.allCases, id: \.self) { rule($0) }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { rules.load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Kept in \(RulesModel.displayPath), which the command-line tools read too.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
            if let problem = rules.problem {
                Text("\(problem) The defaults apply until the file is put right.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.color(for: .high))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let problem = rules.saveProblem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.color(for: .high))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if rules.problem != nil {
                    Button("Read Again") { rules.load() }
                    Button("Replace the File with the Defaults") { rules.save(RuleSettings()) }
                } else {
                    Button("Reset to Defaults") { rules.save(RuleSettings()) }
                        .disabled(rules.settings == RuleSettings())
                }
            }
        }
    }

    private func rule(_ rule: RuleID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(rule.title, isOn: Binding(
                get: { !rules.settings.isOff(rule) },
                set: { isOn in
                    _ = change { settings in
                        settings.setOff(rule, !isOn)
                        return true
                    }
                }))
            if !rules.settings.isOff(rule) {
                ForEach(RuleLimit.of(rule), id: \.self) { limit in
                    LimitField(
                        label: limit.label, unit: limit.unit, requirement: limit.requirement,
                        value: rules.settings.entry(for: limit)
                    ) { text in
                        change { $0.enter(text, for: limit) }
                    }
                    .padding(.leading, 20)
                }
            }
        }
    }

    /// False if the change was refused.
    private func change(_ edit: (inout RuleSettings) -> Bool) -> Bool {
        var settings = rules.settings
        guard edit(&settings) else { return false }
        if settings != rules.settings { rules.save(settings) }
        return true
    }
}

/// A number that is taken when Return is pressed or the field is left.
private struct LimitField: View {
    let label: String
    let unit: String
    let requirement: String
    let value: String
    /// False if it will not do.
    let onCommit: (String) -> Bool

    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var isRefused = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                Spacer()
                TextField(label, text: $text)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .focused($isFocused)
                    .onSubmit(commit)
                Text(unit)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .frame(width: 24, alignment: .leading)
            }
            if isRefused {
                Text(requirement)
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.color(for: .high))
            }
        }
        .onAppear { text = value }
        .onChange(of: value) { _, new in show(new) }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
        // Closing the window does not take the focus away first.
        .onDisappear { if text != value { _ = onCommit(text) } }
    }

    private func commit() {
        isRefused = !onCommit(text)
        // As it is kept: "007" is 7.
        if !isRefused { show(value) }
    }

    private func show(_ new: String) {
        text = new
        isRefused = false
    }
}
