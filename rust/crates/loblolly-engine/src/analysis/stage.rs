use crate::model::document::ExplainDocument;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;
use std::collections::BTreeSet;

/// What ends a stage.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Ending {
    HashTable,
    Sort,
    HashGroups,
    Aggregate,
    SetOperation,
    Bitmap,
    /// A subquery computed the first time its value is needed.
    InitPlan,
    /// A CTE. The exception to "finishes before the next one starts": it is
    /// filled as it is read.
    Cte,
    /// The top of the plan.
    Result,
    Write,
}

impl Ending {
    /// Why nothing after the stage can start before it, or that something can.
    pub fn explanation(self) -> &'static str {
        match self {
            Self::HashTable => {
                "The table has to be complete before the join can look anything up in it."
            }
            Self::Sort => {
                "The first row out could be the last one read, so all of them are read first."
            }
            Self::HashGroups => {
                "Any group could gain another row until the input ends, so none is returned before \
                 then."
            }
            Self::Aggregate => "The answer is one row, known only when the input ends.",
            Self::SetOperation => "Rows are counted on both sides before any can be returned.",
            Self::Bitmap => {
                "The index is read in full to find which pages matter, then the table is read in \
                 page order."
            }
            Self::InitPlan => "Computed once, the first time its value is needed, and reused.",
            Self::Cte => "Filled as it is read, so it overlaps the stage that reads it.",
            Self::Result => "Rows go to the client as this stage produces them.",
            Self::Write => "Each row is written as this stage produces it.",
        }
    }
}

/// A group of nodes that pass rows straight through, up to one that has to
/// finish before the next group can start.
///
/// A plan reads as a tree but does not run as one: a hash table is complete
/// before the first probe. Cutting the tree at such nodes gives the steps the
/// query went through.
#[derive(Clone, Debug, PartialEq)]
pub struct PlanStage {
    /// Position in the order the stages finish, from 1.
    pub number: usize,
    pub ending: Ending,
    /// The node that ends the stage.
    pub head_id: usize,
    /// In printed order. Every node of a plan is in exactly one stage.
    pub node_ids: Vec<usize>,
    pub title: String,
    /// Milliseconds of work by the stage's own nodes. Sums parallel workers, so
    /// it is not time on the clock.
    pub work: Option<f64>,
    pub share: f64,
    /// Rows handed on. None without ANALYZE, and for a bitmap, whose contents
    /// Postgres does not count reliably.
    pub rows: Option<f64>,
    /// How many times the stage ran, when it was more than once.
    pub repeats: Option<f64>,
    pub was_executed: bool,
    /// The number of the stage that uses this one's output. None for the last.
    pub feeds: Option<usize>,
}

impl ExplainDocument {
    /// The plan's stages, in the order they finish.
    pub fn stages(&self) -> Vec<PlanStage> {
        let ending = match self.root().kind {
            NodeKind::ModifyTable => Ending::Write,
            _ => Ending::Result,
        };
        let mut drafts = Vec::new();
        close(self, Draft::new(self.root(), ending, None), &mut drafts);

        let order: Vec<usize> = drafts.iter().map(|draft| draft.head).collect();
        drafts
            .into_iter()
            .enumerate()
            .map(|(index, draft)| draft.finish(self, index + 1, &order))
            .collect()
    }
}

struct Draft {
    head: usize,
    ending: Ending,
    parent_head: Option<usize>,
    nodes: Vec<usize>,
}

impl Draft {
    fn new(head: &PlanNode, ending: Ending, parent_head: Option<usize>) -> Self {
        Self {
            head: head.id,
            ending,
            parent_head,
            nodes: Vec::new(),
        }
    }

    fn finish(mut self, document: &ExplainDocument, number: usize, order: &[usize]) -> PlanStage {
        self.nodes.sort_unstable();
        let head = &document.nodes[self.head];
        let nodes = || self.nodes.iter().map(|&id| &document.nodes[id]);
        let times: Vec<f64> = nodes().filter_map(|n| n.metrics.exclusive_time).collect();
        let loops = head.metrics.actual_loops;
        let is_repeated =
            document.has_actuals() && loops > 1.0 && !document.loops_count_processes(head);
        PlanStage {
            number,
            ending: self.ending,
            head_id: self.head,
            title: title(self.ending, head, nodes()),
            work: (!times.is_empty()).then(|| times.iter().sum()),
            share: nodes().map(|node| document.impact(node)).sum(),
            rows: head
                .metrics
                .total_actual_rows
                .filter(|_| self.ending != Ending::Bitmap),
            repeats: is_repeated.then_some(loops),
            was_executed: head.metrics.was_executed(),
            feeds: self
                .parent_head
                .and_then(|head| order.iter().position(|&id| id == head))
                .map(|index| index + 1),
            node_ids: self.nodes,
        }
    }
}

/// Walks a stage the way the executor does, finishing the stages it waits for
/// before finishing it.
fn close(document: &ExplainDocument, mut draft: Draft, finished: &mut Vec<Draft>) {
    let head = draft.head;
    visit(document, &document.nodes[head], &mut draft, finished);
    finished.push(draft);
}

fn visit(
    document: &ExplainDocument,
    node: &PlanNode,
    draft: &mut Draft,
    finished: &mut Vec<Draft>,
) {
    draft.nodes.push(node.id);
    for child in execution_order(document, node) {
        match ending(child, node) {
            Some(ending) => {
                close(
                    document,
                    Draft::new(child, ending, Some(draft.head)),
                    finished,
                );
            }
            None => visit(document, child, draft, finished),
        }
    }
}

/// Subqueries computed once come first, then a hash join's inner side, which is
/// built before the outer side is read. The rest runs as printed.
fn execution_order<'a>(document: &'a ExplainDocument, node: &'a PlanNode) -> Vec<&'a PlanNode> {
    let (mut order, mut rest): (Vec<_>, Vec<_>) = document
        .children(node)
        .partition(|child| child.is_init_plan());
    if node.kind == NodeKind::HashJoin {
        if let Some(build) = rest.iter().position(|child| child.kind == NodeKind::Hash) {
            order.push(rest.remove(build));
        }
    }
    order.append(&mut rest);
    order
}

fn ending(node: &PlanNode, parent: &PlanNode) -> Option<Ending> {
    if node.is_init_plan() {
        return Some(match node.defined_cte_name() {
            Some(_) => Ending::Cte,
            None => Ending::InitPlan,
        });
    }
    // Whatever sits under a bitmap heap scan builds the bitmap, and the scan
    // starts once it is whole.
    if parent.kind == NodeKind::BitmapHeapScan {
        return Some(Ending::Bitmap);
    }
    blocking(node.kind)
}

/// The same nodes as `NodeKind::is_blocking`, and a test holds them together.
fn blocking(kind: NodeKind) -> Option<Ending> {
    match kind {
        NodeKind::Hash => Some(Ending::HashTable),
        NodeKind::Sort => Some(Ending::Sort),
        NodeKind::HashAggregate => Some(Ending::HashGroups),
        NodeKind::Aggregate => Some(Ending::Aggregate),
        NodeKind::SetOp => Some(Ending::SetOperation),
        _ => None,
    }
}

/// Names the table when the stage reads only one, and says so when it joins,
/// since that is usually most of the work.
fn title<'a>(ending: Ending, head: &PlanNode, nodes: impl Iterator<Item = &'a PlanNode>) -> String {
    let mut joins = false;
    let mut tables = BTreeSet::new();
    for node in nodes {
        joins |= node.kind.is_join();
        if node.kind.is_scan() {
            tables.extend(node.qualified_relation());
        }
    }
    let phrase = |action: &str| match tables.first() {
        _ if joins => format!("Join and {}", action.to_lowercase()),
        Some(table) if tables.len() == 1 => format!("{action} of {table}"),
        _ => action.to_string(),
    };
    let subplan = |otherwise: &str| head.subplan_name.clone().unwrap_or(otherwise.into());
    match ending {
        Ending::HashTable => phrase("Build a hash table"),
        Ending::Sort => phrase("Sort the rows"),
        Ending::HashGroups => phrase("Group the rows"),
        Ending::Aggregate => phrase("Aggregate the rows"),
        Ending::SetOperation => "Compare two sets of rows".into(),
        Ending::Bitmap => match head.subject() {
            Some(index) => format!("Build a bitmap from {index}"),
            None => "Build a bitmap".into(),
        },
        Ending::InitPlan => format!("Compute {}", subplan("a subquery")),
        Ending::Cte => format!("Fill {}", subplan("a CTE")),
        Ending::Write if joins => "Join and write the rows".into(),
        Ending::Write => "Write the rows".into(),
        // The top node can itself be one that holds everything back.
        Ending::Result => match (blocking(head.kind), joins) {
            (Some(Ending::Sort), false) => "Sort and return the rows",
            (Some(Ending::Sort), true) => "Join, sort and return the rows",
            (Some(Ending::HashGroups), false) => "Group and return the rows",
            (Some(Ending::HashGroups), true) => "Join, group and return the rows",
            (Some(Ending::Aggregate), false) => "Aggregate and return the result",
            (Some(Ending::Aggregate), true) => "Join, aggregate and return the result",
            (_, false) => "Return the rows",
            (_, true) => "Join and return the rows",
        }
        .into(),
    }
}

#[cfg(test)]
mod tests;
