import SwiftUI
import UniformTypeIdentifiers
import LoblollyEngine

/// The left pane: the query, with sample loading and the plan-link status.
struct QueryPane: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    /// Set while the user is being asked what to do with the results the
    /// incoming sample would replace. Nil the rest of the time.
    @State private var sampleAwaitingConfirmation: SampleQuery?

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            header
            Divider()

            SQLEditorView(
                text: $model.queryText,
                highlightRanges: model.highlightedQueryRanges,
                isEditable: !model.runState.isRunning,
                // Following the caret into the plan is safe on an edited query:
                // the link index answers only for the text it was built from.
                onCaretMove: { model.selectNode(atQueryOffset: $0) })
                .background(theme.panel)

            Divider()
            footer
        }
        .background(theme.panel)
        .confirmationDialog(
            "Replace the current plan?",
            isPresented: .init(
                get: { sampleAwaitingConfirmation != nil },
                set: { if !$0 { sampleAwaitingConfirmation = nil } }),
            presenting: sampleAwaitingConfirmation
        ) { sample in
            Button("Save Plan…") {
                if savePlan() { model.loadSample(sample) }
            }
            Button("Discard", role: .destructive) { model.loadSample(sample) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Loading a different query clears the plan on screen. "
                 + "Saving keeps the plan and its query together in one file, "
                 + "which you can reopen later.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Text("QUERY")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.textTertiary)

            Spacer()

            if !model.samples.isEmpty { sampleMenu }
            openButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var sampleMenu: some View {
        Menu {
            ForEach(model.samples) { sample in
                Button {
                    // Only worth asking when there is something to lose.
                    if model.hasResults {
                        sampleAwaitingConfirmation = sample
                    } else {
                        model.loadSample(sample)
                    }
                } label: {
                    Text(sample.name)
                    Text(sample.summary)
                }
            }
        } label: {
            Label("Samples", systemImage: "text.book.closed")
                .font(.system(size: 10.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Load a query chosen to exercise a specific plan pathology")
    }

    private var openButton: some View {
        Menu {
            Button("Paste Plan JSON") {
                if let text = NSPasteboard.general.string(forType: .string) {
                    model.loadPlan(json: text)
                }
            }
            Button("Open Plan JSON…") { openPlanFile() }
        } label: {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 10.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Load a plan produced elsewhere")
    }

    /// Writes the current plan out. Returns false if the user backed out or the
    /// write failed, so the caller can leave the results where they are rather
    /// than discarding something that was never saved.
    private func savePlan() -> Bool {
        guard let contents = model.archivedPlan() else { return false }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = model.suggestedPlanFilename
        panel.message = "The query is saved with the plan, so links still work when you reopen it"
        guard panel.runModal() == .OK, let url = panel.url else { return false }

        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    private func openPlanFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an EXPLAIN (FORMAT JSON) file"
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        model.loadPlan(json: text)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 6) {
            if model.queryDivergedFromPlan {
                statusChip(
                    icon: "exclamationmark.triangle.fill",
                    text: "Query edited since this plan — links are stale",
                    color: theme.color(for: .moderate))
            } else if !model.linkIndex.isEmpty {
                statusChip(
                    icon: "link",
                    text: "\(model.linkIndex.linkedNodeIDs.count) nodes linked to the query",
                    color: theme.textTertiary)
            } else if model.statementIsMutating {
                statusChip(
                    icon: "exclamationmark.shield.fill",
                    text: "Modifies data — will run in a rolled-back transaction",
                    color: theme.color(for: .moderate))
            } else {
                statusChip(
                    icon: "character.cursor.ibeam",
                    text: "Click a table name to select its plan node",
                    color: theme.textTertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func statusChip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 8.5))
            Text(text).font(.system(size: 10))
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}
