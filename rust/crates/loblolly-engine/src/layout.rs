//! Where the nodes of a plan go in a diagram of it.
//!
//! The top of the plan is at the top and the scans at the bottom, so rows flow
//! up, which is how a plan is printed and how people talk about it. Every parent
//! sits over the middle of the space its children take: not the tightest packing
//! there is, but nothing overlaps and one subtree can be told from the next.

use crate::model::document::ExplainDocument;

pub const NODE_WIDTH: f64 = 214.0;
pub const NODE_HEIGHT: f64 = 104.0;
/// Between the subtrees of two siblings.
const SIBLING_GAP: f64 = 26.0;
/// Between the bottom of a parent and the top of its children.
const LEVEL_GAP: f64 = 62.0;
const MARGIN: f64 = 56.0;

#[derive(Clone, Debug, PartialEq)]
pub struct Flow {
    pub parent: usize,
    pub child: usize,
    pub rows: f64,
    /// How much of the plan's widest stream this is, 0 to 1. The logarithm of it:
    /// a million rows drawn a thousand times as wide as a thousand are no use.
    pub weight: f64,
    /// Hung off its parent, as an InitPlan or a SubPlan, and not part of the main
    /// stream of rows.
    pub is_subplan: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct PlanLayout {
    /// The top left corner of each node, by id.
    pub corners: Vec<(f64, f64)>,
    /// One for every node but the first.
    pub flows: Vec<Flow>,
    pub width: f64,
    pub height: f64,
}

impl PlanLayout {
    pub fn new(document: &ExplainDocument) -> Self {
        let nodes = &document.nodes;
        // Children come after their parent, so going backwards does them first.
        let mut widths = vec![NODE_WIDTH; nodes.len()];
        for node in nodes.iter().rev().filter(|node| !node.children.is_empty()) {
            let children: f64 = node.children.iter().map(|&id| widths[id]).sum();
            let gaps = SIBLING_GAP * (node.children.len() - 1) as f64;
            widths[node.id] = NODE_WIDTH.max(children + gaps);
        }

        let mut lefts = vec![MARGIN; nodes.len()];
        for node in nodes {
            let mut left = lefts[node.id];
            for &child in &node.children {
                lefts[child] = left;
                left += widths[child] + SIBLING_GAP;
            }
        }
        let top = |depth: usize| MARGIN + depth as f64 * (NODE_HEIGHT + LEVEL_GAP);
        let corner = |id: usize| {
            let left = lefts[id] + (widths[id] - NODE_WIDTH) / 2.0;
            (left, top(nodes[id].depth))
        };

        let rows = |id: usize| {
            let metrics = &nodes[id].metrics;
            metrics.total_actual_rows.unwrap_or(metrics.plan_rows)
        };
        let most = (1..nodes.len()).map(rows).fold(0.0, f64::max);
        let flows = nodes.iter().filter_map(|node| {
            let rows = rows(node.id);
            Some(Flow {
                parent: node.parent?,
                child: node.id,
                rows,
                weight: if rows > 0.0 {
                    (rows.ln_1p() / most.ln_1p()).min(1.0)
                } else {
                    0.0
                },
                is_subplan: matches!(
                    node.parent_relationship.as_deref(),
                    Some("InitPlan" | "SubPlan")
                ),
            })
        });
        let deepest = nodes.iter().map(|node| node.depth).max().unwrap_or(0);
        Self {
            corners: (0..nodes.len()).map(corner).collect(),
            flows: flows.collect(),
            width: widths[0] + 2.0 * MARGIN,
            height: top(deepest) + NODE_HEIGHT + MARGIN,
        }
    }
}
