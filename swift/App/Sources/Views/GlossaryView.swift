import SwiftUI
import LoblollyEngine

/// A browsable reference of every plan node type.
///
/// The inspector explains the node in front of you; this answers "what are all
/// the things I might see?" without needing a plan loaded at all. Both read
/// from `NodeGuide`, so they can never disagree.
struct GlossaryView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selection: NodeExplanation.ID?

    private var entries: [NodeExplanation] { NodeGuide.search(search) }

    var body: some View {
        NavigationSplitView {
            list
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 300)
        } detail: {
            detail
        }
        .frame(minWidth: 720, minHeight: 460)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private var list: some View {
        List(entries, selection: $selection) { entry in
            HStack(spacing: 7) {
                Image(systemName: Theme.symbol(for: entry.kind))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 16)
                Text(entry.title)
                    .font(.system(size: 12))
            }
            .tag(entry.id)
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search node types")
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let entry = entries.first(where: { $0.id == selection }) ?? entries.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: Theme.symbol(for: entry.kind))
                            .font(.system(size: 16))
                            .foregroundStyle(theme.accent)
                        Text(entry.title)
                            .font(.system(size: 19, weight: .semibold))
                    }

                    Text(entry.whatItIs)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    section("Why the planner chooses it", entry.whyChosen)
                    section("What to watch for", entry.whatToWatch)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        } else {
            ContentUnavailableView(
                "No node type selected", systemImage: "sidebar.left")
        }
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.textTertiary)
            Text(body)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
