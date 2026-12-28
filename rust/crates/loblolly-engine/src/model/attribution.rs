//! What each node did itself, as opposed to what its printed figures include.
//!
//! Subtracting the children is right almost everywhere. Two things need the
//! whole tree: where an InitPlan's work was really spent, and how much of a
//! costed subtree a `LIMIT` expects to run.

use super::kind::NodeKind;
use super::node::{BufferUsage, PlanNode};

pub fn apply(nodes: &mut [PlanNode]) {
    let hosts = hosts(nodes);
    for id in 0..nodes.len() {
        // What this node's figures contain that is somebody else's work.
        let mut contained: Vec<usize> = nodes[id].children.clone();
        contained.retain(|&child| !nodes[child].is_init_plan());
        contained.extend(&hosts[id]);

        let sum = |figure: fn(&PlanNode) -> Option<f64>| -> f64 {
            contained.iter().filter_map(|&c| figure(&nodes[c])).sum()
        };
        let own_time = nodes[id]
            .metrics
            .inclusive_time
            .map(|time| (time - sum(|n| n.metrics.inclusive_time)).max(0.0));
        let own_io = nodes[id]
            .metrics
            .io_read_time
            .map(|time| (time - sum(|n| n.metrics.io_read_time)).max(0.0));
        let elsewhere = contained.iter().fold(BufferUsage::default(), |total, &c| {
            total + nodes[c].metrics.buffers
        });
        // Costs do include an InitPlan where it is printed.
        let child_cost: f64 = nodes[id]
            .children
            .iter()
            .map(|&c| nodes[c].metrics.total_cost)
            .sum();

        let metrics = &mut nodes[id].metrics;
        metrics.exclusive_time = own_time;
        metrics.exclusive_io_read_time = own_io;
        metrics.exclusive_buffers = metrics.buffers - elsewhere;
        metrics.exclusive_cost = (metrics.total_cost - child_cost).max(0.0);
    }
    scale_costs(nodes, 0, 1.0);
}

/// Costs are printed as if every node ran to completion, but a `LIMIT` is costed
/// for the part it expects to need. That fraction is what the subtree beneath it
/// adds to the plan's total.
fn scale_costs(nodes: &mut [PlanNode], id: usize, scale: f64) {
    let input = nodes[id].children.iter().copied().find(|&child| {
        !matches!(
            nodes[child].parent_relationship.as_deref(),
            Some("InitPlan" | "SubPlan")
        )
    });
    let own = nodes[id].metrics.total_cost;
    let whole = input.map_or(0.0, |input| nodes[input].metrics.total_cost);
    let mut below = scale;
    if nodes[id].kind == NodeKind::Limit && whole > own {
        below *= own / whole;
        nodes[id].metrics.exclusive_cost = 0.0;
    } else {
        nodes[id].metrics.exclusive_cost *= scale;
    }
    for child in nodes[id].children.clone() {
        let scale = if nodes[child].is_init_plan() {
            scale
        } else {
            below
        };
        scale_costs(nodes, child, scale);
    }
}

/// For each node, the InitPlans whose time its own contains.
///
/// Postgres prints an InitPlan under the node it is attached to but runs it when
/// its result is first needed, so its time is inside whichever node asked.
fn hosts(nodes: &[PlanNode]) -> Vec<Vec<usize>> {
    let mut hosts = vec![Vec::new(); nodes.len()];
    for plan in nodes.iter().filter(|node| node.is_init_plan()) {
        let Some(printed_under) = plan.parent else {
            continue;
        };
        let consumer = match plan.defined_cte_name() {
            Some(name) => cte_driver(nodes, name, plan, printed_under),
            None => value_consumer(nodes, plan, printed_under),
        };
        hosts[consumer.unwrap_or(printed_under)].push(plan.id);
    }
    hosts
}

/// One scan drives a CTE and the rest read what it stored. The driver is the one
/// whose time is large enough to contain it.
fn cte_driver(nodes: &[PlanNode], name: &str, plan: &PlanNode, under: usize) -> Option<usize> {
    let time = |id: usize| nodes[id].metrics.inclusive_time.unwrap_or(0.0);
    nodes[under + 1..nodes[under].end]
        .iter()
        .filter(|node| !plan.subtree().contains(&node.id))
        .filter(|node| node.kind == NodeKind::CteScan && node.cte_name.as_deref() == Some(name))
        .map(|node| node.id)
        // The first of equals, where `max_by` would take the last.
        .reduce(|best, id| if time(id) > time(best) { id } else { best })
}

/// The deepest node whose expressions mention the InitPlan's result: a value
/// used low in the tree is often repeated in the output lists above it.
fn value_consumer(nodes: &[PlanNode], plan: &PlanNode, under: usize) -> Option<usize> {
    let name = plan.subplan_name.as_deref()?;
    // "InitPlan 1" in Postgres 17; "InitPlan 1 (returns $0)" before that, with
    // the expressions saying "$0".
    let reference = match name.split_once("returns ") {
        Some((_, result)) => result.split([')', ',']).next()?.to_string(),
        None => format!("({name})"),
    };
    let mut best: Option<&PlanNode> = None;
    for node in &nodes[nodes[under].subtree()] {
        if !plan.subtree().contains(&node.id)
            && best.is_none_or(|best| node.depth > best.depth)
            && node.mentions(&reference)
        {
            best = Some(node);
        }
    }
    let consumer = best?.id;

    // A Gather on the way evaluates it for its workers before they start, so the
    // time is the Gather's. The highest one, if there are several.
    let mut host = consumer;
    let mut above = consumer;
    while above != under {
        above = nodes[above].parent?;
        if nodes[above].kind.is_gather() {
            host = above;
        }
    }
    Some(host)
}
