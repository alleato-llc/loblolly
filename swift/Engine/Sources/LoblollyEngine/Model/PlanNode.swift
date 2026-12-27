import Foundation

/// One node of a parsed execution plan, with its subtree.
public struct PlanNode: Identifiable, Sendable, Hashable {
    public let id: Int
    public let nodeType: String
    public let kind: NodeKind
    public internal(set) var metrics: NodeMetrics
    public internal(set) var children: [PlanNode]

    /// The node's original JSON object, minus the recursive `Plans` key.
    public let raw: [String: JSONValue]

    // Frequently used descriptive fields, lifted out of `raw` for convenience.
    public let relationName: String?
    public let schemaName: String?
    public let alias: String?
    public let indexName: String?
    public let cteName: String?
    public let functionName: String?
    public let subplanName: String?
    public let parentRelationship: String?
    public let joinType: String?
    public let scanDirection: String?
    public let parallelAware: Bool

    /// Depth from the root, filled in during parsing.
    public let depth: Int

    // MARK: Presentation helpers

    /// `schema.table` when both are known.
    public var qualifiedRelation: String? {
        guard let relationName else { return nil }
        guard let schemaName, schemaName != "public" else { return relationName }
        return "\(schemaName).\(relationName)"
    }

    /// The headline shown on the node card, e.g. `Seq Scan on order_items`.
    public var title: String {
        var text = nodeType

        // EXPLAIN's JSON reports every aggregate as "Aggregate" with the
        // strategy in a separate key, while its text output prints the specific
        // name. Use the specific one -- it is what psql shows, what the docs
        // call it, and the difference between hashing and grouping matters.
        if nodeType == "Aggregate" {
            switch kind {
            case .hashAggregate:  text = "HashAggregate"
            case .groupAggregate: text = "GroupAggregate"
            default:              break
            }
        }
        if let joinType, joinType != "Inner", kind.isJoin {
            text = "\(joinType) \(text)"
        }
        if parallelAware {
            text = "Parallel \(text)"
        }
        return text
    }

    /// The object this node operates on, if any.
    public var subject: String? {
        switch kind {
        case .indexScan, .indexOnlyScan, .bitmapIndexScan:
            return indexName ?? qualifiedRelation
        case .cteScan, .workTableScan:
            return cteName ?? relationName
        case .functionScan, .tableFuncScan:
            return functionName
        default:
            return qualifiedRelation
        }
    }

    /// Predicate-ish EXPLAIN keys, in the order they are worth reading.
    ///
    /// Exposed so the inspector's raw-field dump can exclude them without
    /// keeping its own copy of the list.
    public static let conditionKeys = [
        "Index Cond", "Recheck Cond", "Filter", "One-Time Filter",
        "Hash Cond", "Merge Cond", "Join Filter", "TID Cond",
        "Sort Key", "Group Key", "Hash Key", "Presorted Key",
        "Cache Key", "Conflict Filter",
    ]

    /// Columns this node emits, from `EXPLAIN (VERBOSE)`.
    public var outputColumns: [String] {
        raw["Output"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    /// Predicate-ish fields, in the order they are worth reading.
    public var conditions: [(label: String, value: String)] {
        Self.conditionKeys.compactMap { key in
            guard let value = raw[key] else { return nil }
            let text = value.displayString
            return text.isEmpty ? nil : (key, text)
        }
    }

    /// Depth-first traversal including `self`.
    public var flattened: [PlanNode] {
        [self] + children.flatMap(\.flattened)
    }

    public func node(withID id: Int) -> PlanNode? {
        if self.id == id { return self }
        for child in children {
            if let match = child.node(withID: id) { return match }
        }
        return nil
    }

    /// IDs of every node on the path from the root down to `id`, inclusive.
    public func ancestryPath(to target: Int) -> [Int]? {
        if id == target { return [id] }
        for child in children {
            if let tail = child.ancestryPath(to: target) { return [id] + tail }
        }
        return nil
    }
}

extension PlanNode {
    /// The driving side of a join. Postgres labels children explicitly, but
    /// falls back to positional order on older output.
    public var outerChild: PlanNode? {
        children.first { $0.parentRelationship == "Outer" } ?? children.first
    }

    /// The probed side of a join -- the one that runs once per outer row in a
    /// nested loop, and therefore the one that hurts when it is expensive.
    public var innerChild: PlanNode? {
        if let labelled = children.first(where: { $0.parentRelationship == "Inner" }) {
            return labelled
        }
        return children.count > 1 ? children[1] : nil
    }

    /// Children that are part of the main data flow, excluding InitPlan and
    /// SubPlan attachments.
    public var flowChildren: [PlanNode] {
        children.filter {
            $0.parentRelationship != "InitPlan" && $0.parentRelationship != "SubPlan"
        }
    }
}

extension PlanNode {
    /// `e` for an alias like `e_12`, which is how Postgres names the partitions
    /// of `events e`. Nil when the alias has no such suffix.
    var partitionAliasBase: String? {
        guard let alias, let cut = alias.lastIndex(of: "_") else { return nil }
        let suffix = alias[alias.index(after: cut)...]
        guard cut > alias.startIndex, !suffix.isEmpty, suffix.allSatisfy(\.isNumber)
        else { return nil }
        return String(alias[..<cut])
    }
}
