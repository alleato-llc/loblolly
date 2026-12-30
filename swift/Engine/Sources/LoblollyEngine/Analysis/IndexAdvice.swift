import Foundation

/// A `CREATE INDEX` worth trying, read out of a scan's conditions.
///
/// A candidate and not a verdict: whether an index pays for itself depends on the
/// table's other queries and on how often it is written to, and a plan knows
/// neither. Conditions an ordinary index cannot serve, such as a function of a
/// column or an `OR`, are passed over, and nothing is suggested when none is left.
enum IndexAdvice {

    /// Nil as well when the index a scan already uses has every column there is to
    /// suggest, and for a partition: its index belongs on the table, whose name
    /// the plan does not give.
    static func candidate(for node: PlanNode, in document: ExplainDocument) -> String? {
        guard let relation = node.relationName else { return nil }
        let isUnderAppend = document.allNodes.contains { parent in
            (parent.kind == .append || parent.kind == .mergeAppend)
                && parent.children.contains { $0.id == node.id }
        }
        if isUnderAppend, node.partitionAliasBase != nil { return nil }
        let filtered = columns(of: node, in: "Filter")
        guard !filtered.isEmpty else { return nil }

        var found: [Column]
        switch node.kind {
        case .indexScan, .indexOnlyScan: found = columns(of: node, in: "Index Cond")
        case .bitmapHeapScan:            found = columns(of: node, in: "Recheck Cond")
        default:                         found = []
        }
        let known = Set(found.map(\.name))
        guard !filtered.allSatisfy({ known.contains($0.name) }) else { return nil }
        found += filtered

        // Columns compared for equality first: an index can use only one range,
        // and nothing that comes after it.
        var names: [String] = []
        for column in found where column.isEquality && !names.contains(column.name) {
            names.append(column.name)
        }
        if let range = found.first(where: { !$0.isEquality && !names.contains($0.name) }) {
            names.append(range.name)
        }

        var table = quoted(relation)
        if let schema = node.schemaName, schema != "public" {
            table = "\(quoted(schema)).\(table)"
        }
        return "CREATE INDEX ON \(table) (\(names.joined(separator: ", ")));"
    }

    /// A name as SQL has to spell it.
    static func quoted(_ name: String) -> String {
        let isPlain = !name.isEmpty
            && !(48...57).contains(name.utf8.first!)
            && name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
            && !SQLTokenizer.keywords.contains(name)
        return isPlain ? name : "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private struct Column {
        let name: String
        let isEquality: Bool
    }

    /// The columns a condition compares with something.
    private static func columns(of node: PlanNode, in key: String) -> [Column] {
        let condition = ConditionText(node.raw[key]?.stringValue ?? "")
        let alias = node.alias ?? ""
        return condition.clauses.compactMap { clause in
            clause.comparison(alias: alias).map { Column(name: $0.column, isEquality: $0.isEquality) }
        }
    }
}

/// Part of a condition as Postgres prints it. Works in bytes: everything looked
/// for is ASCII, and what is not can only be in a name or a string.
struct ConditionText {
    private let bytes: [UInt8]

    /// Columns of the row itself, which cannot be indexed.
    private static let systemColumns: Set<String> = [
        "ctid", "tableoid", "xmin", "xmax", "cmin", "cmax",
    ]

    init(_ text: String) { bytes = Array(text.utf8) }
    private init(_ bytes: some Collection<UInt8>) { self.bytes = Array(bytes) }

    private var text: String { String(decoding: bytes, as: UTF8.self) }

    private func hasPrefix(_ prefix: String, at index: Int = 0) -> Bool {
        bytes[index...].starts(with: prefix.utf8)
    }

    /// The parts that all have to hold. None if any one of several is enough.
    var clauses: [ConditionText] {
        let whole = withoutBrackets
        var parts: [ConditionText] = []
        var start = 0
        var index = 0
        while index < whole.bytes.count {
            if whole.hasPrefix(" OR ", at: index) { return [] }
            if whole.hasPrefix(" AND ", at: index) {
                parts.append(ConditionText(whole.bytes[start..<index]))
                index += 5
                start = index
            } else {
                index += whole.step(at: index)
            }
        }
        if !whole.bytes.isEmpty { parts.append(ConditionText(whole.bytes[start...])) }
        return parts
    }

    /// `alias.column = something`, as its column and whether it is an equality.
    func comparison(alias: String) -> (column: String, isEquality: Bool)? {
        let clause = withoutBrackets
        let operand: ConditionText
        var rest: ArraySlice<UInt8>
        if clause.hasPrefix("(") {
            // `(column)::text`, which is how a varchar is compared. Other casts
            // change the value, and an index on the column does not help those.
            let end = clause.step(at: 0)
            guard end >= 2, clause.hasPrefix("::text", at: end) else { return nil }
            operand = ConditionText(clause.bytes[1..<(end - 1)])
            rest = clause.bytes[(end + 6)...]
        } else {
            guard var end = clause.nameEnd(at: 0) else { return nil }
            if clause.hasPrefix(".", at: end) {
                guard let last = clause.nameEnd(at: end + 1) else { return nil }
                end = last
            }
            operand = ConditionText(clause.bytes[..<end])
            rest = clause.bytes[end...]
        }

        guard let first = operand.nameEnd(at: 0) else { return nil }
        var qualifier: ConditionText?
        var column = operand
        if operand.hasPrefix(".", at: first) {
            qualifier = ConditionText(operand.bytes[..<first])
            column = ConditionText(operand.bytes[(first + 1)...])
        }
        guard column.nameEnd(at: 0) == column.bytes.count,
              !Self.systemColumns.contains(column.text),
              qualifier.map({ $0.unquoted == alias }) ?? true
        else { return nil }

        let space = UInt8(ascii: " ")
        guard rest.first == space else { return nil }
        rest = rest.dropFirst()
        guard let gap = rest.firstIndex(of: space) else { return nil }
        let isEquality: Bool
        switch String(decoding: rest[..<gap], as: UTF8.self) {
        case "=":                 isEquality = true
        case "<", ">", "<=", ">=": isEquality = false
        default:                  return nil
        }
        let value = ConditionText(rest[(gap + 1)...])
        guard !value.hasPrefix("ALL "), !value.refers(to: qualifier) else { return nil }
        return (column.text, isEquality)
    }

    /// Whether the other side of a comparison is made of the same row, which
    /// leaves nothing to look up in an index.
    private func refers(to qualifier: ConditionText?) -> Bool {
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "'") {
                index += step(at: index)
                continue
            }
            guard let end = nameEnd(at: index) else {
                index += 1
                continue
            }
            if let qualifier {
                if bytes[index..<end].elementsEqual(qualifier.bytes), hasPrefix(".", at: end) {
                    return true
                }
            } else {
                // With no qualifiers to go by, a word on its own is a column. One
                // in capitals is a keyword, and before a bracket or a dot it is a
                // function or a relation.
                let isKeyword = (65...90).contains(bytes[index])
                let isFollowed = end < bytes.count && "(. ".utf8.contains(bytes[end])
                if startsOperand(at: index), !isKeyword, !isFollowed { return true }
            }
            index = end
        }
        return false
    }

    /// Whether a value begins here, and not the name of a type or its second word.
    private func startsOperand(at index: Int) -> Bool {
        let before = bytes[..<index]
        let last = before.last { $0 != UInt8(ascii: "(") }
        let isCast = zip(before, before.dropFirst()).contains {
            $0 == UInt8(ascii: ":") && $1 == UInt8(ascii: ":")
        }
        return (last == nil || last == UInt8(ascii: " ")) && !isCast
    }

    /// Without the brackets around all of it.
    private var withoutBrackets: ConditionText {
        var text = self
        while text.bytes.count >= 2, text.hasPrefix("("), text.step(at: 0) == text.bytes.count {
            text = ConditionText(text.bytes[1..<(text.bytes.count - 1)])
        }
        return text
    }

    /// How far it is to what follows: past a whole string, quoted name or bracketed
    /// part, or else past one byte.
    private func step(at index: Int) -> Int {
        let opening = bytes[index]
        var at = index + 1
        if opening == UInt8(ascii: "(") {
            while at < bytes.count, bytes[at] != UInt8(ascii: ")") { at += step(at: at) }
            return min(at + 1, bytes.count) - index
        }
        guard opening == UInt8(ascii: "'") || opening == UInt8(ascii: "\"") else { return 1 }
        while at < bytes.count {
            if bytes[at] == opening {
                guard at + 1 < bytes.count, bytes[at + 1] == opening else { return at + 1 - index }
                at += 1
            }
            at += 1
        }
        return bytes.count - index
    }

    /// Where the name that starts at `index` ends. Nil if none does.
    private func nameEnd(at index: Int) -> Int? {
        guard index < bytes.count else { return nil }
        if bytes[index] == UInt8(ascii: "\"") { return index + step(at: index) }
        func starts(_ byte: UInt8) -> Bool {
            (97...122).contains(byte) || (65...90).contains(byte) || byte == 95 || byte >= 0x80
        }
        guard starts(bytes[index]) else { return nil }
        return bytes[index...].firstIndex {
            !(starts($0) || (48...57).contains($0) || $0 == UInt8(ascii: "$"))
        } ?? bytes.count
    }

    private var unquoted: String {
        guard bytes.count >= 2, bytes.first == UInt8(ascii: "\""), bytes.last == UInt8(ascii: "\"")
        else { return text }
        return String(decoding: bytes[1..<(bytes.count - 1)], as: UTF8.self)
            .replacingOccurrences(of: "\"\"", with: "\"")
    }
}
