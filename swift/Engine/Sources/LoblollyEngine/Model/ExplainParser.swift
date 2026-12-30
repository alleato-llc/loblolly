import Foundation

public enum ExplainParseError: LocalizedError {
    case notJSON(underlying: String)
    case unexpectedShape(String)
    case missingPlan

    public var errorDescription: String? {
        switch self {
        case .notJSON(let underlying):
            return """
            This does not look like EXPLAIN output in JSON format. \
            Re-run the query with EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON).
            (\(underlying))
            """
        case .unexpectedShape(let detail):
            return "Unexpected EXPLAIN JSON structure: \(detail)"
        case .missingPlan:
            return "The JSON parsed, but contains no \"Plan\" object."
        }
    }
}

public enum ExplainParser {
    /// Parses the JSON produced by `EXPLAIN (FORMAT JSON)`.
    ///
    /// Accepts either the usual single-element array or a bare object, and
    /// tolerates the leading/trailing whitespace you get from copy-paste.
    ///
    /// `query` is the statement to link the plan against. When it is nil the
    /// plan's own `Query Text` is used if it carries one -- `auto_explain`
    /// writes that key, and so does this app when it saves a plan, so a file
    /// from either source arrives with its statement already attached.
    public static func parse(json text: String, query: String? = nil) throws -> ExplainDocument {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ExplainParseError.notJSON(underlying: "input was empty")
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw ExplainParseError.notJSON(underlying: "input was not valid UTF-8")
        }

        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ExplainParseError.notJSON(underlying: error.localizedDescription)
        }

        // psql returns [ { "Plan": ... } ]; some tools hand back the object.
        let object: [String: JSONValue]
        switch value {
        case .array(let items):
            guard let first = items.first?.objectValue else {
                throw ExplainParseError.unexpectedShape(
                    "top-level array did not contain an object")
            }
            object = first
        case .object(let dictionary):
            object = dictionary
        default:
            throw ExplainParseError.unexpectedShape(
                "expected an array or object at the top level")
        }

        guard let planObject = object["Plan"]?.objectValue else {
            throw ExplainParseError.missingPlan
        }

        var counter = 0
        let root = PlanAttribution.apply(
            to: buildNode(from: planObject, depth: 0, counter: &counter))
        let allNodes = root.flattened
        let totalWork = allNodes.compactMap(\.metrics.exclusiveTime).reduce(0, +)

        var truncated: Set<Int> = []
        markTruncatedByLimit(root, isBelowLimit: false, into: &truncated)

        var parallel: [Int: Int] = [:]
        markParallelSubtree(root, processes: nil, into: &parallel)

        let triggers: [TriggerReport] = (object["Triggers"]?.arrayValue ?? [])
            .compactMap { entry in
                guard let fields = entry.objectValue else { return nil }
                return TriggerReport(
                    name: fields["Trigger Name"]?.stringValue ?? "trigger",
                    constraint: fields["Constraint Name"]?.stringValue,
                    relation: fields["Relation"]?.stringValue ?? "",
                    time: fields["Time"]?.doubleValue ?? 0,
                    calls: fields["Calls"]?.doubleValue ?? 0)
            }
            // Triggers with no calls are noise.
            .filter { $0.calls > 0 || $0.time > 0 }

        var settings: [String: String] = [:]
        for (key, value) in object["Settings"]?.objectValue ?? [:] {
            settings[key] = value.displayString
        }

        let planningBuffers = object["Planning"]?.objectValue.map(bufferUsage(from:))

        return ExplainDocument(
            root: root,
            planningTime: object["Planning Time"]?.doubleValue,
            executionTime: object["Execution Time"]?.doubleValue,
            planningBuffers: planningBuffers,
            triggers: triggers,
            settings: settings,
            jit: object["JIT"]?.objectValue,
            queryIdentifier: object["Query Identifier"]?.stringValue,
            queryText: query ?? object[PlanArchive.queryTextKey]?.stringValue,
            allNodes: allNodes,
            truncatedByLimit: truncated,
            processesByNode: parallel,
            totalWork: totalWork)
    }

    /// Records every node underneath a `Limit`.
    ///
    /// `Limit` itself is not marked -- it produces exactly what it promised.
    /// Everything below it may have been stopped early.
    private static func markTruncatedByLimit(
        _ node: PlanNode,
        isBelowLimit: Bool,
        into truncated: inout Set<Int>
    ) {
        if isBelowLimit { truncated.insert(node.id) }
        // A Limit truncates what feeds it, but only down to the first blocking
        // node: a Sort or Hash reads its whole input regardless, so everything
        // below one runs to completion and its estimates are fair game.
        let childrenAreTruncated =
            (isBelowLimit || node.kind == .limit) && !node.kind.isBlocking
        for child in node.children where !child.isInitPlan {
            markTruncatedByLimit(
                child, isBelowLimit: childrenAreTruncated || stopsEarly(child, under: node),
                into: &truncated)
        }
        // An InitPlan is not fed through the node it is printed under. A scalar
        // one runs to its own end whatever is above, and one for an EXISTS stops
        // at its first row: that is the one that has no columns. A CTE is pulled
        // by the scans that read it, so it stops early only if every one of them
        // does.
        for plan in node.children where plan.isInitPlan {
            let readers = plan.definedCTEName.map { name in
                node.flattened.filter { $0.kind == .cteScan && $0.cteName == name }
            } ?? []
            let isExists = plan.definedCTEName == nil && plan.raw["Plan Width"]?.doubleValue == 0
            let stopsEarly = isExists
                || !readers.isEmpty && readers.allSatisfy { truncated.contains($0.id) }
            markTruncatedByLimit(plan, isBelowLimit: stopsEarly, into: &truncated)
        }
    }

    /// Whether a node leaves off reading a child once it has what it needs, with no
    /// `LIMIT` in the query to say so.
    private static func stopsEarly(_ child: PlanNode, under node: PlanNode) -> Bool {
        switch node.kind {
        case .mergeJoin:
            // Once either side has run out, nothing in the other can match.
            return true
        case .nestedLoop:
            // One match answers the question.
            return node.innerChild?.id == child.id
                && (node.joinType == "Semi" || node.joinType == "Anti"
                    || node.raw["Inner Unique"]?.stringValue == "true")
        default:
            guard child.parentRelationship == "SubPlan", let name = child.subplanName
            else { return false }
            return node.mentions("EXISTS(\(name))")
        }
    }

    /// Records every node below a `Gather` or `Gather Merge`, with how many
    /// processes ran that subtree.
    ///
    /// The gather node itself is excluded: it runs in the leader and collects
    /// results, so its own loop count is ordinary.
    private static func markParallelSubtree(
        _ node: PlanNode,
        processes: Int?,
        into parallel: inout [Int: Int]
    ) {
        if let processes { parallel[node.id] = processes }
        let isGather = node.kind == .gather || node.kind == .gatherMerge
        for child in node.children {
            // An InitPlan of a Gather runs in the leader, before the workers.
            var below = processes
            if isGather, processes == nil, !child.isInitPlan {
                // Each process runs the Gather's child once per run of the
                // Gather, so its loops count them -- including whether the
                // leader took part.
                below = max(1, Int(child.metrics.actualLoops
                    / max(1, node.metrics.actualLoops)))
            }
            markParallelSubtree(child, processes: below, into: &parallel)
        }
    }

    // MARK: Node construction

    private static func buildNode(
        from object: [String: JSONValue],
        depth: Int,
        counter: inout Int
    ) -> PlanNode {
        // Assign ids in pre-order so a node's id is stable for a given plan and
        // reads in the same order as the printed plan.
        let id = counter
        counter += 1

        let children = (object["Plans"]?.arrayValue ?? []).compactMap { child -> PlanNode? in
            guard let childObject = child.objectValue else { return nil }
            return buildNode(from: childObject, depth: depth + 1, counter: &counter)
        }

        var raw = object
        raw.removeValue(forKey: "Plans")

        let nodeType = object["Node Type"]?.stringValue ?? "Unknown"
        var kind = NodeKind(nodeType: nodeType)
        // "Aggregate" covers three very different strategies; the JSON reports
        // which one in a sibling key.
        if kind == .aggregate, let strategy = object["Strategy"]?.stringValue {
            switch strategy {
            case "Hashed":  kind = .hashAggregate
            case "Sorted":  kind = .groupAggregate
            default:        break
            }
        }

        let metrics = buildMetrics(from: object, nodeType: nodeType, children: children)

        return PlanNode(
            id: id,
            nodeType: nodeType,
            kind: kind,
            metrics: metrics,
            children: children,
            raw: raw,
            relationName: object["Relation Name"]?.stringValue,
            schemaName: object["Schema"]?.stringValue,
            alias: object["Alias"]?.stringValue,
            indexName: object["Index Name"]?.stringValue,
            cteName: object["CTE Name"]?.stringValue,
            functionName: object["Function Name"]?.stringValue,
            subplanName: object["Subplan Name"]?.stringValue,
            parentRelationship: object["Parent Relationship"]?.stringValue,
            joinType: object["Join Type"]?.stringValue,
            scanDirection: object["Scan Direction"]?.stringValue,
            parallelAware: object["Parallel Aware"]?.boolValue ?? false,
            depth: depth)
    }

    private static func buildMetrics(
        from object: [String: JSONValue],
        nodeType: String,
        children: [PlanNode]
    ) -> NodeMetrics {
        var metrics = NodeMetrics()

        metrics.actualTotalTime = object["Actual Total Time"]?.doubleValue
        metrics.actualStartupTime = object["Actual Startup Time"]?.doubleValue
        metrics.actualLoops = object["Actual Loops"]?.doubleValue ?? 1
        metrics.actualRows = object["Actual Rows"]?.doubleValue
        metrics.planRows = object["Plan Rows"]?.doubleValue ?? 0
        metrics.planWidth = object["Plan Width"]?.intValue ?? 0
        metrics.startupCost = object["Startup Cost"]?.doubleValue ?? 0
        metrics.totalCost = object["Total Cost"]?.doubleValue ?? 0

        // Postgres reports per-iteration timings; multiply by loops to get the
        // node's real contribution. For nodes below a Gather this yields the
        // sum across workers, which is what we want when ranking work done.
        if let perLoop = metrics.actualTotalTime {
            metrics.inclusiveTime = perLoop * metrics.actualLoops
        }
        if let rows = metrics.actualRows {
            metrics.totalActualRows = rows * metrics.actualLoops
        }

        // Exclusive time is what makes a plan readable: it attributes cost to
        // the node that actually incurred it rather than to its ancestors.
        // SubPlan children can make this go slightly negative, so clamp rather
        // than show a nonsense number. InitPlans need the whole tree to place
        // and are settled afterwards by `PlanAttribution`.
        if let inclusive = metrics.inclusiveTime {
            let childTime = children.reduce(0.0) { $0 + ($1.metrics.inclusiveTime ?? 0) }
            metrics.exclusiveTime = max(0, inclusive - childTime)
        }
        let childCost = children.reduce(0.0) { $0 + $1.metrics.totalCost }
        metrics.exclusiveCost = max(0, metrics.totalCost - childCost)

        metrics.buffers = bufferUsage(from: object)
        let childBuffers = children.reduce(BufferUsage()) { $0 + $1.metrics.buffers }
        metrics.exclusiveBuffers = metrics.buffers - childBuffers

        // One key before Postgres 17, split by buffer type since.
        let readTimes = ["I/O Read Time", "Shared I/O Read Time", "Local I/O Read Time"]
            .compactMap { object[$0]?.doubleValue }
        metrics.ioReadTime = readTimes.isEmpty ? nil : readTimes.reduce(0, +)
        metrics.ioWriteTime = object["I/O Write Time"]?.doubleValue
            ?? object["Shared I/O Write Time"]?.doubleValue

        metrics.workersPlanned = object["Workers Planned"]?.intValue
        metrics.workersLaunched = object["Workers Launched"]?.intValue

        metrics.rowsRemovedByFilter = object["Rows Removed by Filter"]?.doubleValue
        metrics.rowsRemovedByJoinFilter = object["Rows Removed by Join Filter"]?.doubleValue
        metrics.rowsRemovedByIndexRecheck =
            object["Rows Removed by Index Recheck"]?.doubleValue
        metrics.heapFetches = object["Heap Fetches"]?.doubleValue

        metrics.sortMethod = object["Sort Method"]?.stringValue
        metrics.sortSpaceUsedKB = object["Sort Space Used"]?.doubleValue
        metrics.sortSpaceType = object["Sort Space Type"]?.stringValue

        metrics.hashBatches = object["Hash Batches"]?.intValue
        metrics.originalHashBatches = object["Original Hash Batches"]?.intValue
        metrics.hashBuckets = object["Hash Buckets"]?.intValue
        metrics.peakMemoryUsageKB = object["Peak Memory Usage"]?.doubleValue

        // Compare like with like: both Plan Rows and Actual Rows are
        // per-iteration figures, so neither is scaled by loops here.
        //
        // Three cases have no comparison to make. A node that never ran reports
        // 0 rows because nothing asked it for any. BitmapAnd and BitmapOr
        // produce a bitmap, not rows, and always report 0. And with COSTS off
        // there is no estimate.
        let isRowless = nodeType == "BitmapAnd" || nodeType == "BitmapOr"
        if let actual = metrics.actualRows, metrics.wasExecuted, !isRowless,
           object["Plan Rows"] != nil {
            let estimated = max(metrics.planRows, 1)
            let observed = max(actual, 1)
            metrics.estimateWasLow = observed > estimated
            metrics.estimationFactor = metrics.estimateWasLow
                ? observed / estimated
                : estimated / observed
        }

        return metrics
    }

    private static func bufferUsage(from object: [String: JSONValue]) -> BufferUsage {
        BufferUsage(
            sharedHit: object["Shared Hit Blocks"]?.intValue ?? 0,
            sharedRead: object["Shared Read Blocks"]?.intValue ?? 0,
            sharedDirtied: object["Shared Dirtied Blocks"]?.intValue ?? 0,
            sharedWritten: object["Shared Written Blocks"]?.intValue ?? 0,
            localHit: object["Local Hit Blocks"]?.intValue ?? 0,
            localRead: object["Local Read Blocks"]?.intValue ?? 0,
            localDirtied: object["Local Dirtied Blocks"]?.intValue ?? 0,
            localWritten: object["Local Written Blocks"]?.intValue ?? 0,
            tempRead: object["Temp Read Blocks"]?.intValue ?? 0,
            tempWritten: object["Temp Written Blocks"]?.intValue ?? 0)
    }
}
