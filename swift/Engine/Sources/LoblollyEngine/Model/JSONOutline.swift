import Foundation

/// One line of a JSON document viewed as a tree.
///
/// A plan is a deeply nested document with a handful of interesting keys per
/// level, so reading it as text means scrolling past everything you are not
/// looking for. As an outline the same document is navigable: collapse the
/// subtree you have finished with and the next one is on screen.
public struct JSONOutlineNode: Identifiable, Sendable, Hashable {

    public enum Kind: String, Sendable, Hashable {
        case object, array, string, number, boolean, null

        /// Whether this node can be folded, which is also whether it has
        /// children worth counting.
        public var isContainer: Bool { self == .object || self == .array }
    }

    /// Path from the root, e.g. `0.Plan.Plans.1`. Stable across rebuilds of
    /// the same document, which is what lets expansion survive a redraw.
    public let id: String
    /// The key in the parent object, or the index in the parent array. Nil at
    /// the root.
    public let key: String?
    public let kind: Kind
    /// Rendered value, for leaves only.
    public let value: String?
    public let children: [JSONOutlineNode]
    public let depth: Int

    public var isContainer: Bool { kind.isContainer }

    /// What a collapsed container shows instead of its contents.
    ///
    /// The count matters more than the braces: "Plans [2]" says there are two
    /// child nodes under this one, which is the question being asked when you
    /// look at a collapsed plan.
    public var summary: String? {
        switch kind {
        case .object: return "{\(children.count)}"
        case .array:  return "[\(children.count)]"
        default:      return nil
        }
    }
}

/// Turns `JSONValue` into an outline, and flattens it for display.
public enum JSONOutline {

    /// Builds the tree. Object keys are sorted so two runs of the same plan
    /// present their fields in the same order.
    public static func build(_ value: JSONValue, key: String? = nil) -> JSONOutlineNode {
        node(value, key: key, path: key ?? "$", depth: 0)
    }

    /// Parses and builds in one step. Nil when the text is not JSON.
    public static func build(json text: String) -> JSONOutlineNode? {
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return nil }
        return build(value)
    }

    private static func node(
        _ value: JSONValue,
        key: String?,
        path: String,
        depth: Int
    ) -> JSONOutlineNode {
        switch value {
        case .object(let fields):
            let children = fields.keys.sorted().map { name in
                node(fields[name]!, key: name, path: "\(path).\(name)", depth: depth + 1)
            }
            return JSONOutlineNode(
                id: path, key: key, kind: .object, value: nil,
                children: children, depth: depth)

        case .array(let items):
            let children = items.enumerated().map { index, item in
                node(item, key: "\(index)", path: "\(path).\(index)", depth: depth + 1)
            }
            return JSONOutlineNode(
                id: path, key: key, kind: .array, value: nil,
                children: children, depth: depth)

        case .string(let text):
            return leaf(path, key, .string, text, depth)
        case .number, .integer:
            // `stringValue` already drops the `.0` from whole numbers, which
            // matters here: `"Actual Loops": 3.0` is not what the server said.
            return leaf(path, key, .number, value.stringValue ?? "0", depth)
        case .bool(let flag):
            return leaf(path, key, .boolean, flag ? "true" : "false", depth)
        case .null:
            return leaf(path, key, .null, "null", depth)
        }
    }

    private static func leaf(
        _ path: String,
        _ key: String?,
        _ kind: JSONOutlineNode.Kind,
        _ value: String,
        _ depth: Int
    ) -> JSONOutlineNode {
        JSONOutlineNode(
            id: path, key: key, kind: kind, value: value, children: [], depth: depth)
    }

    // MARK: - Display

    /// The rows to draw, given which containers are open.
    ///
    /// Flattened here rather than by nesting views: a plan outline is thousands
    /// of rows, and a flat array is what a lazy list can draw only the visible
    /// part of. It is also the filtering step, which does not belong in a view.
    public static func rows(
        of root: JSONOutlineNode,
        expanded: Set<String>
    ) -> [JSONOutlineNode] {
        var output: [JSONOutlineNode] = []
        append(root, expanded: expanded, into: &output)
        return output
    }

    private static func append(
        _ node: JSONOutlineNode,
        expanded: Set<String>,
        into output: inout [JSONOutlineNode]
    ) {
        output.append(node)
        guard node.isContainer, expanded.contains(node.id) else { return }
        for child in node.children {
            append(child, expanded: expanded, into: &output)
        }
    }

    /// Every container in the tree, for "expand all".
    public static func containerIDs(of root: JSONOutlineNode) -> Set<String> {
        var ids: Set<String> = []
        collectContainers(root, into: &ids)
        return ids
    }

    private static func collectContainers(
        _ node: JSONOutlineNode,
        into ids: inout Set<String>
    ) {
        guard node.isContainer else { return }
        ids.insert(node.id)
        for child in node.children {
            collectContainers(child, into: &ids)
        }
    }

    /// Containers down to `depth`, which is what the view opens with.
    ///
    /// A plan opened fully collapsed shows one line, and opened fully expanded
    /// shows a wall; a couple of levels lands on the root, its plan and that
    /// plan's immediate children.
    public static func containerIDs(
        of root: JSONOutlineNode,
        throughDepth depth: Int
    ) -> Set<String> {
        var ids: Set<String> = []
        collectContainers(root, throughDepth: depth, into: &ids)
        return ids
    }

    private static func collectContainers(
        _ node: JSONOutlineNode,
        throughDepth depth: Int,
        into ids: inout Set<String>
    ) {
        guard node.isContainer, node.depth <= depth else { return }
        ids.insert(node.id)
        for child in node.children {
            collectContainers(child, throughDepth: depth, into: &ids)
        }
    }

    /// The subtree under `node` as JSON text, for copying one branch out.
    ///
    /// A branch keeps its own key (`"Plan": { … }`), which is a fragment rather
    /// than a document -- that is what you want when pasting it next to
    /// something else. Everything below it is valid JSON.
    public static func text(of node: JSONOutlineNode) -> String {
        var lines: [String] = []
        write(node, indent: 0, labelled: true, into: &lines)
        return lines.joined(separator: "\n")
    }

    private static func write(
        _ node: JSONOutlineNode,
        indent: Int,
        labelled: Bool,
        into lines: inout [String]
    ) {
        let pad = String(repeating: "  ", count: indent)
        // Array elements are keyed by index for identity, but an index is not
        // a JSON key: emitting it would produce `[ "0": … ]`, which does not
        // parse.
        let label = labelled ? (node.key.map { "\(quoted($0)): " } ?? "") : ""

        switch node.kind {
        case .object, .array:
            let open = node.kind == .object ? "{" : "["
            let close = node.kind == .object ? "}" : "]"
            if node.children.isEmpty {
                lines.append("\(pad)\(label)\(open)\(close)")
                return
            }
            lines.append("\(pad)\(label)\(open)")
            for (index, child) in node.children.enumerated() {
                write(child, indent: indent + 1, labelled: node.kind == .object, into: &lines)
                if index < node.children.count - 1 {
                    lines[lines.count - 1] += ","
                }
            }
            lines.append("\(pad)\(close)")

        case .string:
            lines.append("\(pad)\(label)\(quoted(node.value ?? ""))")
        case .number, .boolean, .null:
            lines.append("\(pad)\(label)\(node.value ?? "null")")
        }
    }

    /// A JSON string literal. Filters routinely contain quoted identifiers, and
    /// output lists contain newlines.
    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(text) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }
}
