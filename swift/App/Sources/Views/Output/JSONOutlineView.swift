import SwiftUI
import LoblollyEngine

/// The plan document as a foldable outline, filling its panel.
///
/// A plan is a deep document with a few interesting keys per level, so reading
/// it as text means scrolling past everything you are not looking for. Folded,
/// the shape is the navigation: collapse the subtree you have finished with and
/// the next one is on screen.
struct JSONOutlineView: View {
    @Environment(\.theme) private var theme

    let root: JSONOutlineNode

    @State private var expanded: Set<String> = []

    /// Two levels: the root, the document inside it, and that document's own
    /// keys. Fully collapsed shows one line; fully expanded shows a wall.
    private static let initialDepth = 2

    private var rows: [JSONOutlineNode] {
        JSONOutline.rows(of: root, expanded: expanded)
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { node in
                        row(node)
                    }
                }
                .padding(.vertical, 4)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { reset() }
        .onChange(of: root) { _, _ in reset() }
    }

    private func reset() {
        expanded = JSONOutline.containerIDs(of: root, throughDepth: Self.initialDepth)
    }

    // MARK: - Rows

    private func row(_ node: JSONOutlineNode) -> some View {
        HStack(spacing: 4) {
            // Indent by depth, then the twisty, so keys at the same level line
            // up whether or not they have children.
            Spacer().frame(width: CGFloat(node.depth) * 13)

            if node.isContainer, !node.children.isEmpty {
                Button {
                    toggle(node)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7.5, weight: .bold))
                        .rotationEffect(.degrees(expanded.contains(node.id) ? 90 : 0))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 10)
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 10)
            }

            if let key = node.key {
                Text(key)
                    .foregroundStyle(node.isContainer ? theme.textPrimary : theme.textSecondary)
                Text(":")
                    .foregroundStyle(theme.textTertiary)
            }

            if let value = node.value {
                Text(display(value, kind: node.kind))
                    .foregroundStyle(color(for: node.kind))
                    .lineLimit(1)
                    .textSelection(.enabled)
            } else if let summary = node.summary {
                Text(summary)
                    .foregroundStyle(theme.textTertiary)
            }

            Spacer(minLength: 8)
        }
        .font(.system(size: 10.5, design: .monospaced))
        .frame(height: 17)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { toggle(node) }
        .contextMenu { menu(node) }
    }

    /// Strings are quoted, as they are in the document. Without the quotes a
    /// `"3"` and a `3` look identical, and the difference is exactly the kind
    /// of thing someone reads raw JSON to check.
    private func display(_ value: String, kind: JSONOutlineNode.Kind) -> String {
        kind == .string ? "\"\(value)\"" : value
    }

    private func color(for kind: JSONOutlineNode.Kind) -> Color {
        switch kind {
        case .string:  return theme.syntaxString
        case .number:  return theme.syntaxNumber
        case .boolean: return theme.syntaxKeyword
        case .null:    return theme.textTertiary
        default:       return theme.textPrimary
        }
    }

    private func toggle(_ node: JSONOutlineNode) {
        guard node.isContainer else { return }
        if expanded.contains(node.id) {
            expanded.remove(node.id)
        } else {
            expanded.insert(node.id)
        }
    }

    @ViewBuilder
    private func menu(_ node: JSONOutlineNode) -> some View {
        Button("Copy Value") { copy(node.value ?? JSONOutline.text(of: node)) }
        Button("Copy Branch as JSON") { copy(JSONOutline.text(of: node)) }
        if node.isContainer {
            Divider()
            Button("Expand This Branch") {
                expanded.formUnion(JSONOutline.containerIDs(of: node))
            }
            Button("Collapse This Branch") {
                expanded.subtract(JSONOutline.containerIDs(of: node))
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: 8) {
            Button("Expand All") { expanded = JSONOutline.containerIDs(of: root) }
            Button("Collapse All") { expanded = [] }
            Button("Reset") { reset() }

            Spacer()

            Text("\(rows.count) lines shown")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(theme.textTertiary)
        }
        .buttonStyle(.plain)
        .font(.system(size: 10))
        .foregroundStyle(theme.accent)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(theme.panelAlt.opacity(0.6))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
