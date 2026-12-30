import Foundation

/// Corrections to per-node figures that need the whole tree.
///
/// `ExplainParser` computes each node from itself and its children, which is
/// right almost everywhere. Two things are not visible from there: where an
/// InitPlan's work was really spent, and how much of a costed subtree a `LIMIT`
/// expects to run.
enum PlanAttribution {

    static func apply(to root: PlanNode) -> PlanNode {
        var hosts: [Int: [PlanNode]] = [:]
        assignHosts(root, scope: [:], hosts: &hosts)
        return corrected(root, hosts: hosts, costScale: 1)
    }

    // MARK: - InitPlans

    /// Decides, for each InitPlan, which node's reported time contains it.
    ///
    /// Postgres prints an InitPlan under the node it is attached to but runs it
    /// when its result is first needed, so its time is inside whichever node
    /// asked -- for a CTE, the scan that read it. Subtracting it from the node
    /// it is printed under leaves it counted twice: the scan of a cheap CTE
    /// shows up as the hotspot, holding the CTE's own time.
    private static func assignHosts(
        _ node: PlanNode,
        scope: [String: PlanNode],
        hosts: inout [Int: [PlanNode]]
    ) {
        var scope = scope
        for plan in node.children where plan.isInitPlan {
            let consumer: PlanNode?
            if let name = plan.definedCTEName {
                scope[name] = plan
                // One scan drives the CTE and the rest read what it stored; the
                // driver is the one whose time is large enough to contain it.
                consumer = scans(of: name, under: node, excluding: plan.id)
                    .max { ($0.metrics.inclusiveTime ?? 0) < ($1.metrics.inclusiveTime ?? 0) }
            } else {
                consumer = findConsumer(of: plan, under: node)
            }
            hosts[(consumer ?? node).id, default: []].append(plan)
        }
        for child in node.children { assignHosts(child, scope: scope, hosts: &hosts) }
    }

    private static func scans(
        of name: String, under node: PlanNode, excluding definition: Int
    ) -> [PlanNode] {
        node.children
            .filter { $0.id != definition }
            .flatMap(\.flattened)
            .filter { $0.kind == .cteScan && $0.cteName == name }
    }

    /// The deepest node whose expressions mention the InitPlan's result.
    ///
    /// Deepest, because a value used low in the tree is often repeated in the
    /// output lists above it. A `Gather` on the way evaluates it for its
    /// workers, before they start, so the time is the Gather's.
    private static func findConsumer(of plan: PlanNode, under node: PlanNode) -> PlanNode? {
        guard let name = plan.subplanName else { return nil }
        // "InitPlan 1" in Postgres 17; "InitPlan 1 (returns $0)" before that,
        // with the expressions saying "$0".
        let reference: String
        if let start = name.range(of: "returns ") {
            reference = String(name[start.upperBound...].prefix { $0 != ")" && $0 != "," })
        } else {
            reference = "(\(name))"
        }

        var best: (node: PlanNode, depth: Int)?
        func visit(_ candidate: PlanNode, gather: PlanNode?) {
            if candidate.id == plan.id { return }
            if candidate.mentions(reference), candidate.depth > (best?.depth ?? -1) {
                best = (gather ?? candidate, candidate.depth)
            }
            let isGather = candidate.kind == .gather || candidate.kind == .gatherMerge
            for child in candidate.children {
                visit(child, gather: gather ?? (isGather ? candidate : nil))
            }
        }
        visit(node, gather: nil)
        return best?.node
    }

    // MARK: - Applying

    private static func corrected(
        _ node: PlanNode,
        hosts: [Int: [PlanNode]],
        costScale: Double
    ) -> PlanNode {
        var copy = node
        // What this node's figures contain that is somebody else's work.
        let contained = node.children.filter { !$0.isInitPlan } + (hosts[node.id] ?? [])

        if let inclusive = node.metrics.inclusiveTime {
            let other = contained.reduce(0) { $0 + ($1.metrics.inclusiveTime ?? 0) }
            copy.metrics.exclusiveTime = max(0, inclusive - other)
        }
        if let inclusive = node.metrics.ioReadTime {
            let other = contained.reduce(0) { $0 + ($1.metrics.ioReadTime ?? 0) }
            copy.metrics.exclusiveIOReadTime = max(0, inclusive - other)
        }
        copy.metrics.exclusiveBuffers = node.metrics.buffers
            - contained.reduce(BufferUsage()) { $0 + $1.metrics.buffers }

        // Costs are printed as if each node ran to completion. A LIMIT is
        // costed for the part it expects to need, so that fraction is what the
        // subtree below it contributes to the plan's total.
        var childScale = costScale
        if node.kind == .limit, let input = node.flowChildren.first,
           input.metrics.totalCost > node.metrics.totalCost {
            childScale *= node.metrics.totalCost / input.metrics.totalCost
            copy.metrics.exclusiveCost = 0
        } else {
            copy.metrics.exclusiveCost *= costScale
        }

        copy.children = node.children.map {
            corrected($0, hosts: hosts, costScale: $0.isInitPlan ? costScale : childScale)
        }
        return copy
    }
}

extension PlanNode {
    var isInitPlan: Bool { parentRelationship == "InitPlan" }

    /// The CTE this subplan computes, from a name like `CTE tree`.
    var definedCTEName: String? {
        guard isInitPlan, let subplanName, subplanName.hasPrefix("CTE ") else { return nil }
        return String(subplanName.dropFirst(4))
    }

    /// Whether any of the node's expressions contain `text`.
    func mentions(_ text: String) -> Bool {
        raw.contains { $0.key != "Subplan Name" && $0.value.displayString.contains(text) }
    }
}
