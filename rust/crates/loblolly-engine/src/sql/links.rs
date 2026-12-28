use super::token::{tokenize, Token, TokenKind};
use crate::model::document::ExplainDocument;
use crate::model::node::PlanNode;
use std::collections::{BTreeMap, HashMap};
use std::ops::Range;

/// How strongly a piece of the query belongs to a node, weakest first.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum LinkRole {
    /// A column the node returns.
    Output,
    /// A column or a literal it tests, joins or sorts by.
    Condition,
    /// The table or alias it reads.
    Relation,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkedRange {
    /// In bytes of the query.
    pub range: Range<usize>,
    pub role: LinkRole,
}

/// Which parts of a query each node of its plan answers for.
///
/// EXPLAIN prints expressions in its own words: casts added, brackets moved,
/// literals rewritten. So this matches what comes through unchanged, which is
/// names and string literals, and leaves out what does not.
#[derive(Clone, Debug, Default)]
pub struct QueryLinks {
    /// The text the ranges are offsets into. They mean nothing for any other, so
    /// it is kept with them.
    query: String,
    by_node: HashMap<usize, Vec<LinkedRange>>,
    /// Where the names of tables are, and the nodes that read them.
    relations: Vec<(Range<usize>, usize)>,
}

impl QueryLinks {
    pub fn new(document: &ExplainDocument, query: &str) -> Self {
        let places = Places::new(&tokenize(query));
        let by_node = document
            .nodes
            .iter()
            .map(|node| (node.id, node_ranges(node, &places)))
            .filter(|(_, ranges)| !ranges.is_empty())
            .collect();
        let relations = document
            .nodes
            .iter()
            .flat_map(|node| {
                let ranges = relation_ranges(node, &places).into_iter();
                ranges.map(|range| (range, node.id))
            })
            .collect();
        Self {
            query: query.into(),
            by_node,
            relations,
        }
    }

    pub fn query(&self) -> &str {
        &self.query
    }

    /// What a node answers for, in the order it appears in the query.
    pub fn ranges(&self, node_id: usize) -> &[LinkedRange] {
        self.by_node.get(&node_id).map_or(&[], Vec::as_slice)
    }

    /// How many nodes answer for some part of the query.
    pub fn linked_nodes(&self) -> usize {
        self.by_node.len()
    }

    /// The nodes that read the table named at a place in the query. Only tables:
    /// a column is in what several nodes say, and which of them it stood for
    /// would be a guess.
    pub fn nodes_at(&self, offset: usize) -> impl Iterator<Item = usize> + '_ {
        let here = move |(range, _): &&(Range<usize>, usize)| range.contains(&offset);
        self.relations.iter().filter(here).map(|(_, id)| *id)
    }
}

/// Where each name and literal turns up in the query. Names are in lower case,
/// which is what Postgres does with one that is not quoted.
#[derive(Default)]
struct Places {
    names: HashMap<String, Vec<Range<usize>>>,
    /// `alias.column`, lit up as one piece and not three.
    qualified: HashMap<(String, String), Vec<Range<usize>>>,
    literals: HashMap<String, Vec<Range<usize>>>,
}

impl Places {
    fn new(tokens: &[Token]) -> Self {
        let mut places = Self::default();
        for token in tokens {
            let range = token.range.clone();
            if token.is_name() {
                let name = token.text.to_lowercase();
                places.names.entry(name).or_default().push(range);
            } else if token.kind == TokenKind::String {
                let text = token.text.clone();
                places.literals.entry(text).or_default().push(range);
            }
        }
        for three in tokens.windows(3) {
            if let Some(pair) = qualified_name(three) {
                let range = three[0].range.start..three[2].range.end;
                places.qualified.entry(pair).or_default().push(range);
            }
        }
        places
    }

    fn named(&self, name: &str) -> &[Range<usize>] {
        self.names
            .get(&name.to_lowercase())
            .map_or(&[], Vec::as_slice)
    }
}

/// `alias.column` at the start of `tokens`, in lower case.
fn qualified_name(tokens: &[Token]) -> Option<(String, String)> {
    match tokens {
        [first, dot, second, ..] if first.is_name() && dot.text == "." && second.is_name() => {
            Some((first.text.to_lowercase(), second.text.to_lowercase()))
        }
        _ => None,
    }
}

fn node_ranges(node: &PlanNode, places: &Places) -> Vec<LinkedRange> {
    let conditions: Vec<String> = node
        .conditions()
        .into_iter()
        .map(|(_, text)| text)
        .collect();
    let found = [
        (LinkRole::Relation, relation_ranges(node, places)),
        (
            LinkRole::Condition,
            expression_ranges(&conditions.join(" "), places),
        ),
        (
            LinkRole::Output,
            expression_ranges(&node.output().join(" "), places),
        ),
    ];

    // Of those that start at one place, the longest, and then the strongest.
    // Length first: an alias claims every `o`, the one in `o.status` too, and
    // the whole column says more.
    let mut best: BTreeMap<usize, LinkedRange> = BTreeMap::new();
    for (role, ranges) in found {
        for range in ranges {
            let link = LinkedRange { range, role };
            let rank = |link: &LinkedRange| (link.range.len(), link.role);
            best.entry(link.range.start)
                .and_modify(|best| {
                    if rank(&link) > rank(best) {
                        *best = link.clone();
                    }
                })
                .or_insert(link);
        }
    }
    best.into_values().collect()
}

/// The table or alias a node reads. The alias first, as it is the one that tells
/// the two sides of a self-join apart. An index is not looked for: its name is
/// almost never in the query.
fn relation_ranges(node: &PlanNode, places: &Places) -> Vec<Range<usize>> {
    let function = node.function_name.as_deref();
    [
        node.alias.as_deref(),
        node.relation_name.as_deref(),
        // The partitions of `events e` are scanned as `e_1` and `e_2`, and
        // neither is in the query.
        node.partition_alias_base(),
        node.cte_name.as_deref(),
        function,
        function.and_then(|name| name.rsplit('.').next()),
    ]
    .into_iter()
    .flatten()
    .map(|name| places.named(name))
    .find(|ranges| !ranges.is_empty())
    .unwrap_or_default()
    .to_vec()
}

fn expression_ranges(expression: &str, places: &Places) -> Vec<Range<usize>> {
    let tokens = tokenize(expression);
    let is = |index: usize, text: &str| tokens[index].text == text;
    let mut ranges = Vec::new();
    for (index, token) in tokens.iter().enumerate() {
        // The type in a `::type` cast, which Postgres added.
        if index >= 2 && is(index - 1, ":") && is(index - 2, ":") {
            continue;
        }
        if token.kind == TokenKind::String {
            ranges.extend_from_slice(places.literals.get(&token.text).map_or(&[], Vec::as_slice));
        } else if let Some(pair) = qualified_name(&tokens[index..]) {
            // The plan may qualify a column that the query does not.
            let found = match places.qualified.get(&pair) {
                Some(found) => found,
                None => places.named(&pair.1),
            };
            ranges.extend_from_slice(found);
        } else if token.is_name() && !(index >= 1 && is(index - 1, ".")) {
            ranges.extend_from_slice(places.named(&token.text));
        }
    }
    ranges
}
