import SwiftUI
import LoblollyEngine

/// How running a query is offered, and whether its rows are collected.
struct RunSettingsView: View {
    @Environment(Preferences.self) private var preferences
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var preferences = preferences

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                buttons(preferences: preferences)
                Divider()
                console(preferences: preferences)
                Divider()
                results(preferences: preferences)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Run buttons

    private func buttons(preferences: Preferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Run buttons")

            Picker("", selection: Bindable(preferences).runButtonStyle) {
                ForEach(RunButtonStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(preferences.runButtonStyle.detail)
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Both are always in the Plan menu regardless, with the same "
                 + "shortcuts.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Console

    private func console(preferences: Preferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Console")

            Picker("", selection: Bindable(preferences).consoleTransactionMode) {
                ForEach(ConsoleTransactionMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(preferences.consoleTransactionMode.detail)
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Text("This is what the console starts in; the panel has the same "
                 + "switch for changing it mid-session. Transaction is the "
                 + "default: the console is the one part of this app that "
                 + "changes data for real, and a wrong DELETE you have to "
                 + "confirm is a moment's annoyance where a wrong DELETE "
                 + "already applied is an afternoon with a backup.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Reads never open a transaction, whichever mode you are in — "
                 + "holding one open for a SELECT would pin a snapshot and keep "
                 + "the session idle in transaction for as long as you read, "
                 + "and a read has nothing to undo.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Result rows

    private func results(preferences: Preferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Result rows")

            Toggle("Collect the rows the statement returns",
                   isOn: Bindable(preferences).collectsResultRows)

            // The cost is the whole reason this is a choice, so it is stated
            // rather than buried: EXPLAIN ANALYZE discards the statement's
            // output, so the only way to show rows is to run it again.
            Text("EXPLAIN ANALYZE runs the statement but throws its rows away — the "
                 + "plan is all it hands back. Collecting rows therefore runs the "
                 + "statement a second time, roughly doubling what each analysis "
                 + "costs the server. The plan is measured first, so the extra run "
                 + "cannot warm the cache and flatter the timings.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("Fetch at most")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                Picker("", selection: Bindable(preferences).resultFetchLimit) {
                    ForEach(Preferences.fetchLimitChoices, id: \.self) { limit in
                        Text("\(limit) rows").tag(limit)
                    }
                }
                .labelsHidden()
                .fixedSize()

                Text("and show")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                Picker("", selection: Bindable(preferences).resultPageSize) {
                    ForEach(Preferences.pageSizeChoices, id: \.self) { size in
                        Text("\(size) per page").tag(size)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .disabled(!preferences.collectsResultRows)

            // The two numbers do different jobs and it is worth being clear
            // which is the real boundary.
            Text("The grid pages through everything fetched, so the page size is "
                 + "only how much is on screen at once. The fetch limit is the real "
                 + "boundary: rows are read in one pass inside the transaction, "
                 + "which is then rolled back and the connection closed, so there "
                 + "is nothing left to ask for more from. Paging on the server "
                 + "would mean holding that transaction — and its locks — open for "
                 + "as long as someone browses.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Statements that write are never re-run: a second INSERT can fail "
                 + "on a constraint the first one satisfied, which would turn a good "
                 + "analysis into an error.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(theme.textTertiary)
    }
}
