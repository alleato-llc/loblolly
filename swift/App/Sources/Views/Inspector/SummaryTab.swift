import SwiftUI
import LoblollyEngine

// MARK: - Summary

struct SummaryTab: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        if let summary = model.summary {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(summary.headline)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)

                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: summary.verdictSeverity.symbolName)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(theme.color(for: summary.verdictSeverity))
                            .padding(.top, 1.5)
                        Text(summary.verdict)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // The headline and verdict above are the point of the tab and
                // stay put. Everything below it is a section that can be folded
                // away, the same as in the node inspector.
                InspectorSection(title: "At a glance") {
                    statGrid(summary.stats)
                }

                if model.lastRunWasRolledBack {
                    rollbackNotice
                }

                InspectorSection(title: "What happened") {
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(Array(summary.paragraphs.enumerated()), id: \.offset) { _, text in
                            Text(text)
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(2)
                        }
                    }
                }

                if let document = model.document, !document.settings.isEmpty {
                    settingsSection(document.sortedSettings)
                }
            }
        }
    }

    private func statGrid(_ stats: [PlanSummary.Stat]) -> some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
            spacing: 8
        ) {
            ForEach(stats) { stat in
                VStack(alignment: .leading, spacing: 1) {
                    Text(stat.label.uppercased())
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(theme.textTertiary)
                    Text(stat.value)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(
                            stat.severity.map { theme.color(for: $0) } ?? theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let caption = stat.caption {
                        Text(caption)
                            .font(.system(size: 9.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(theme.panelAlt, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .help(stat.explanation)
            }
        }
    }

    /// Makes the safety net visible: ANALYZE really ran the statement, and the
    /// transaction really was rolled back.
    private var rollbackNotice: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(theme.color(for: .low))
            Text("Ran inside a transaction that was rolled back — no data was changed.")
                .font(.system(size: 10.5))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color(for: .low).opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
    }

    private func settingsSection(_ settings: [(key: String, value: String)]) -> some View {
        InspectorSection(
            title: "Non-default settings",
            badge: "\(settings.count)",
            startsCollapsed: true
        ) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(settings, id: \.key) { key, value in
                    HStack(alignment: .top) {
                        Text(key)
                            .foregroundStyle(theme.textSecondary)
                        Spacer(minLength: 8)
                        Text(value)
                            .foregroundStyle(theme.textPrimary)
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                }
            }
        }
    }
}
