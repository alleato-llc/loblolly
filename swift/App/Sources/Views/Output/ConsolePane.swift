import SwiftUI
import LoblollyEngine

/// A psql-style console against the configured server.
///
/// The one place in the app where a statement is not rolled back. Everything
/// else here runs inside a transaction that is always undone, which is the
/// right default for a tool you point at production -- but a console that
/// quietly discarded your `INSERT` would be worse than one that runs it, so
/// this one runs it, and says so.
struct ConsolePane: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(ConsoleModel.self) private var console

    @State private var input = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            scrollback
            Divider()
            prompt
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onTapGesture { isFocused = true }
    }

    // MARK: - Scrollback

    private var scrollback: some View {
        ScrollViewReader { scroller in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if console.entries.isEmpty { banner }
                    ForEach(console.entries) { entry in
                        ConsoleEntryView(entry: entry, isExpanded: console.isExpanded)
                            .id(entry.id)
                    }
                    // Anchors the auto-scroll below the last entry.
                    Color.clear.frame(height: 1).id(Self.bottomAnchor)
                }
                .padding(10)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: console.entries.count) { _, _ in
                withAnimation { scroller.scrollTo(Self.bottomAnchor, anchor: .bottom) }
            }
        }
    }

    private static let bottomAnchor = -1

    private var banner: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Connected to \(model.settings.displayTarget) as "
                 + "\(model.settings.username) when you run something.")
            Text("Statements here run for real — they are not rolled back.")
                .foregroundStyle(theme.color(for: .moderate))
            Text("\\? lists the backslash commands.")
        }
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(theme.textTertiary)
    }

    // MARK: - Prompt

    private var prompt: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(promptText)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(console.isRunning ? theme.textTertiary : theme.accent)

            TextField("", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .focused($isFocused)
                .lineLimit(1...6)
                .disabled(console.isRunning)
                .onSubmit(submit)
                .onKeyPress(.upArrow) { recall(console.previousInHistory()) }
                .onKeyPress(.downArrow) { recall(console.nextInHistory()) }

            if console.isRunning {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(theme.panelAlt.opacity(0.6))
    }

    private var promptText: String {
        "\(model.settings.database)=#"
    }

    private func submit() {
        let text = input
        input = ""
        Task {
            await console.run(
                text, settings: model.settings, password: model.password)
        }
    }

    /// Arrow keys walk the history, but only when the field is on one line --
    /// otherwise Up would jump out of a statement being edited instead of
    /// moving the caret within it.
    private func recall(_ entry: String?) -> KeyPress.Result {
        guard let entry, !input.contains("\n") else { return .ignored }
        input = entry
        return .handled
    }
}

/// One command and its answer.
private struct ConsoleEntryView: View {
    @Environment(\.theme) private var theme
    let entry: ConsoleEntry
    let isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !entry.command.isEmpty {
                Text(entry.command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .textSelection(.enabled)
            }
            body(for: entry.body)
            if let duration = entry.duration {
                Text("Time: \(Fmt.duration(duration))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
            }
        }
    }

    @ViewBuilder
    private func body(for body: ConsoleEntry.Body) -> some View {
        switch body {
        case .rows(let result):
            if isExpanded {
                ConsoleExpandedRows(result: result)
            } else {
                ConsoleGrid(result: result)
            }
            Text(footer(for: result))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(theme.textTertiary)

        case .status(let message):
            Text(message)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(theme.textSecondary)
                .textSelection(.enabled)

        case .failure(let message):
            Text(message)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(theme.color(for: .critical))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

        case .help:
            VStack(alignment: .leading, spacing: 1) {
                ForEach(ConsoleParser.helpLines, id: \.command) { line in
                    HStack(spacing: 8) {
                        Text(line.command)
                            .foregroundStyle(theme.accent)
                            .frame(width: 110, alignment: .leading)
                        Text(line.description)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
            .font(.system(size: 10.5, design: .monospaced))
        }
    }

    private func footer(for result: QueryResult) -> String {
        let count = result.rows.count
        let noun = count == 1 ? "row" : "rows"
        return result.isTruncated
            ? "(first \(count) \(noun); the console keeps 500)"
            : "(\(count) \(noun))"
    }
}
