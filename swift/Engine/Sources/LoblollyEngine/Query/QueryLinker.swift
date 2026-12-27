import Foundation

/// How strongly a stretch of query text belongs to a plan node.
///
/// Ordered weakest to strongest: when two roles claim the same text the
/// stronger one wins, so a table name never gets downgraded to an output
/// column just because it also appears in a SELECT list.
public enum LinkRole: Int, Sendable, Hashable, Comparable {
    /// A column this node emits.
    case output = 0
    /// A column or literal this node tests -- a filter, join or sort key.
    case condition = 1
    /// The table or alias this node reads.
    case relation = 2

    public static func < (lhs: LinkRole, rhs: LinkRole) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A stretch of query text attributed to a plan node.
public struct LinkedRange: Sendable, Hashable {
    public let range: NSRange
    public let role: LinkRole
}

/// A two-way map between plan nodes and the places in the query text that
/// produced them.
///
/// Selecting `Seq Scan on order_items oi` highlights `shop.order_items oi` in
/// the editor; clicking `oi` in the editor selects that scan. This is what
/// makes a plan readable to someone who did not write the query -- the graph
/// stops being an abstract tree and becomes an annotation of the SQL.
///
/// Beyond the table name, a node also claims the columns and literals it
/// actually works on, pulled out of the expression strings EXPLAIN reports
/// (`Hash Cond`, `Filter`, `Sort Key`, `Output`, ...). Those strings are
/// Postgres's own rendering rather than the user's text -- casts are added,
/// expressions are reparenthesised, and literals are normalised -- so matching
/// works at the level of *atoms* (qualified column references and literals)
/// rather than whole expressions. In practice the aliases come back verbatim,
/// which is enough to light up the right fragment of the query.
public struct QueryLinkIndex: Sendable {
    public let tokens: [SQLToken]

    /// The exact text these ranges are offsets into.
    ///
    /// Held so the index can refuse to answer for any other text. Every range
    /// here is a character offset, which means it is meaningless the moment the
    /// query changes -- applied to an edited statement it highlights half a
    /// token here and an empty span there. Carrying the text and checking it is
    /// what makes that impossible rather than merely discouraged.
    public let queryText: String

    /// Ranges in the query that each node is responsible for.
    private let nodeRanges: [Int: [LinkedRange]]
    /// Relation ranges with the nodes that claim them, for hit-testing.
    private let owners: [(range: NSRange, nodeIDs: [Int])]

    public static let empty = QueryLinkIndex(
        tokens: [], queryText: "", nodeRanges: [:], owners: [])

    private init(
        tokens: [SQLToken],
        queryText: String,
        nodeRanges: [Int: [LinkedRange]],
        owners: [(range: NSRange, nodeIDs: [Int])]
    ) {
        self.tokens = tokens
        self.queryText = queryText
        self.nodeRanges = nodeRanges
        self.owners = owners
    }

    /// Whether this index still describes `query`.
    public func matches(_ query: String) -> Bool { query == queryText }

    /// Ranges a node claims in `query`, or none if `query` is not the text this
    /// index was built from.
    public func ranges(for nodeID: Int, in query: String) -> [LinkedRange] {
        guard matches(query) else { return [] }
        return nodeRanges[nodeID] ?? []
    }

    /// Nodes anchored to the token containing `offset` (a UTF-16 index into
    /// `query`), or none if `query` is not the text this index was built from.
    ///
    /// Deliberately limited to relation ranges. Columns are shared by many
    /// nodes -- `o.status` is tested by one node and emitted by three -- so
    /// hit-testing them would make clicking around the query select nodes
    /// unpredictably.
    public func nodes(at offset: Int, in query: String) -> [Int] {
        guard matches(query) else { return [] }
        for owner in owners where NSLocationInRange(offset, owner.range) {
            return owner.nodeIDs
        }
        return []
    }

    /// Nodes that were successfully anchored to some text.
    public var linkedNodeIDs: Set<Int> { Set(nodeRanges.keys) }

    public var isEmpty: Bool { nodeRanges.isEmpty }

    // MARK: - Building

    public static func build(document: ExplainDocument, query: String) -> QueryLinkIndex {
        let tokens = SQLTokenizer.tokenize(query)
        guard !tokens.isEmpty else { return .empty }

        // Identifier occurrences, keyed case-insensitively. Postgres folds
        // unquoted names to lower case, so this matches its own behaviour.
        var identifiers: [String: [NSRange]] = [:]
        for token in tokens where token.isNameLike {
            identifiers[token.text.lowercased(), default: []].append(token.range)
        }

        // Adjacent `alias . column` triples, so a qualified reference can be
        // highlighted as one span rather than three fragments.
        var qualified: [String: [NSRange]] = [:]
        for index in tokens.indices where index + 2 < tokens.count {
            let first = tokens[index], dot = tokens[index + 1], second = tokens[index + 2]
            guard first.isNameLike, dot.text == ".", second.isNameLike else { continue }
            let key = "\(first.text.lowercased()).\(second.text.lowercased())"
            let span = NSRange(
                location: first.range.location,
                length: NSMaxRange(second.range) - first.range.location)
            qualified[key, default: []].append(span)
        }

        var literals: [String: [NSRange]] = [:]
        for token in tokens where token.kind == .string {
            literals[token.text, default: []].append(token.range)
        }

        var nodeRanges: [Int: [LinkedRange]] = [:]
        var claims: [String: [Int]] = [:]

        for node in document.allNodes {
            // Strongest first: whatever a later, weaker role also matches will
            // be discarded by `merge`.
            var found: [LinkedRange] = []

            for range in relationRanges(for: node, identifiers: identifiers) {
                found.append(LinkedRange(range: range, role: .relation))
                claims["\(range.location):\(range.length)", default: []].append(node.id)
            }

            let conditionText = node.conditions.map(\.value).joined(separator: " ")
            for range in expressionRanges(
                in: conditionText, qualified: qualified,
                identifiers: identifiers, literals: literals) {
                found.append(LinkedRange(range: range, role: .condition))
            }

            let outputText = (node.raw["Output"]?.arrayValue ?? [])
                .compactMap(\.stringValue)
                .joined(separator: " ")
            for range in expressionRanges(
                in: outputText, qualified: qualified,
                identifiers: identifiers, literals: literals) {
                found.append(LinkedRange(range: range, role: .output))
            }

            let merged = merge(found)
            if !merged.isEmpty { nodeRanges[node.id] = merged }
        }

        var owners: [(range: NSRange, nodeIDs: [Int])] = claims.compactMap { key, ids in
            let parts = key.split(separator: ":")
            guard parts.count == 2,
                  let location = Int(parts[0]),
                  let length = Int(parts[1]) else { return nil }
            return (NSRange(location: location, length: length), ids)
        }
        owners.sort { $0.range.length < $1.range.length }

        return QueryLinkIndex(
            tokens: tokens, queryText: query, nodeRanges: nodeRanges, owners: owners)
    }

    /// The table or alias a node reads.
    ///
    /// An explicit alias wins because it is unambiguous even in a self-join.
    /// Index names are deliberately not used -- they almost never appear in the
    /// query text -- so an index scan links to the table it reads.
    private static func relationRanges(
        for node: PlanNode,
        identifiers: [String: [NSRange]]
    ) -> [NSRange] {
        var candidates: [String] = []
        if let alias = node.alias { candidates.append(alias) }
        if let relation = node.relationName, relation != node.alias {
            candidates.append(relation)
        }
        // The partitions of `events e` are scanned as `e_1`, `e_2`: neither that
        // nor the partition's own name appears in the query.
        if let base = node.partitionAliasBase { candidates.append(base) }
        if let cte = node.cteName { candidates.append(cte) }
        if let function = node.functionName {
            candidates.append(function)
            if let bare = function.split(separator: ".").last {
                candidates.append(String(bare))
            }
        }

        for name in candidates {
            if let ranges = identifiers[name.lowercased()], !ranges.isEmpty {
                return ranges
            }
        }
        return []
    }

    /// Finds the parts of the query that an EXPLAIN expression refers to.
    ///
    /// Postgres renders expressions its own way, so a verbatim search would
    /// find nothing. Instead this pulls out the atoms that do survive the round
    /// trip -- `alias.column` references and string literals -- and locates
    /// those. Literals that Postgres rewrites (a date widened to a full
    /// timestamp, say) simply do not match, which is preferable to guessing.
    private static func expressionRanges(
        in expression: String,
        qualified: [String: [NSRange]],
        identifiers: [String: [NSRange]],
        literals: [String: [NSRange]]
    ) -> [NSRange] {
        guard !expression.isEmpty else { return [] }
        let parts = SQLTokenizer.tokenize(expression)
        var ranges: [NSRange] = []

        for index in parts.indices {
            let token = parts[index]

            // Skip the type name in a `::type` cast -- Postgres adds those, and
            // `text` or `numeric` would otherwise match unrelated identifiers.
            if index >= 2, parts[index - 1].text == ":", parts[index - 2].text == ":" {
                continue
            }

            if token.kind == .string {
                ranges.append(contentsOf: literals[token.text] ?? [])
                continue
            }

            guard token.isNameLike else { continue }

            // Prefer the qualified form, so `o.status` highlights as one span.
            if index + 2 < parts.count,
               parts[index + 1].text == ".",
               parts[index + 2].isNameLike {
                let key = "\(token.text.lowercased()).\(parts[index + 2].text.lowercased())"
                if let matches = qualified[key], !matches.isEmpty {
                    ranges.append(contentsOf: matches)
                    continue
                }
                // The plan qualifies it but the query does not; fall back to the
                // bare column name.
                ranges.append(
                    contentsOf: identifiers[parts[index + 2].text.lowercased()] ?? [])
                continue
            }

            // A bare identifier: skip the qualifier half of a pair already
            // handled above, and skip keywords the tokenizer recognised.
            if index >= 1, parts[index - 1].text == "." { continue }
            if token.kind == .keyword { continue }
            ranges.append(contentsOf: identifiers[token.text.lowercased()] ?? [])
        }
        return ranges
    }

    /// Collapses claims that start at the same place, keeping the longest span
    /// and breaking ties by role strength.
    ///
    /// Length has to win over role here. An alias claims every occurrence of
    /// `o`, including the one inside `o.status`, and that one-character
    /// relation range starts at exactly the same offset as the eight-character
    /// condition range for the column. Preferring the stronger role would
    /// highlight a lone `o` and discard the column reference entirely --
    /// exactly the information this is meant to surface. The alias still keeps
    /// its own standalone occurrence in the FROM clause, which is the anchor
    /// that matters.
    private static func merge(_ ranges: [LinkedRange]) -> [LinkedRange] {
        var best: [Int: LinkedRange] = [:]
        for entry in ranges {
            guard let existing = best[entry.range.location] else {
                best[entry.range.location] = entry
                continue
            }
            if entry.range.length > existing.range.length
                || (entry.range.length == existing.range.length
                    && entry.role > existing.role) {
                best[entry.range.location] = entry
            }
        }
        return best.values.sorted { $0.range.location < $1.range.location }
    }
}
