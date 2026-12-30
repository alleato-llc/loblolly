use super::attribution;
use super::document::{ExplainDocument, TriggerReport};
use super::json::{self, Object};
use super::kind::NodeKind;
use super::node::{BufferUsage, NodeMetrics, PlanNode};
use crate::analysis::rule_settings::RuleSettings;
use serde::Deserialize;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fmt;

/// The key a saved plan keeps its statement under. `auto_explain` writes it too.
pub(crate) const QUERY_TEXT: &str = "Query Text";

/// Nested levels of JSON accepted, two to a plan node. Everything that walks a
/// plan does so recursively, so there has to be a limit.
const MAX_DEPTH: usize = 512;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ParseError {
    NotJson(String),
    UnexpectedShape(&'static str),
    MissingPlan,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotJson(reason) => write!(
                f,
                "This does not look like EXPLAIN output in JSON format. \
                 Re-run the query with EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON).\n({reason})"
            ),
            Self::UnexpectedShape(detail) => {
                write!(f, "Unexpected EXPLAIN JSON structure: {detail}")
            }
            Self::MissingPlan => write!(f, "The JSON parsed, but contains no \"Plan\" object."),
        }
    }
}

impl std::error::Error for ParseError {}

/// Reads the output of `EXPLAIN (FORMAT JSON)`: the usual array of one, or the
/// bare object some tools hand back.
///
/// `query` is the statement it came from. Without one, the plan's own
/// `Query Text` is used if it has it.
pub fn parse(text: &str, query: Option<&str>) -> Result<ExplainDocument, ParseError> {
    let object = match read(text)? {
        Value::Array(items) => match items.into_iter().next() {
            Some(Value::Object(object)) => object,
            _ => {
                return Err(ParseError::UnexpectedShape(
                    "top-level array did not contain an object",
                ))
            }
        },
        Value::Object(object) => object,
        _ => {
            return Err(ParseError::UnexpectedShape(
                "expected an array or object at the top level",
            ))
        }
    };
    let Some(Value::Object(plan)) = object.get("Plan") else {
        return Err(ParseError::MissingPlan);
    };

    let mut nodes = Vec::new();
    build(plan, None, 0, &mut nodes);
    attribution::apply(&mut nodes);

    let mut document = ExplainDocument {
        total_work: nodes.iter().filter_map(|n| n.metrics.exclusive_time).sum(),
        nodes,
        planning_time: json::get_number(&object, "Planning Time"),
        execution_time: json::get_number(&object, "Execution Time"),
        triggers: triggers(&object),
        settings: settings(&object),
        jit: object.get("JIT").and_then(Value::as_object).cloned(),
        query_text: query
            .map(str::to_string)
            .or_else(|| json::get_text(&object, QUERY_TEXT)),
        truncated_by_limit: HashSet::new(),
        processes_by_node: HashMap::new(),
        unindexed_foreign_keys: Vec::new(),
        rules: RuleSettings::default(),
    };
    let mut truncated = HashSet::new();
    mark_truncated(&document, document.root(), false, &mut truncated);
    let mut processes = HashMap::new();
    mark_parallel(&document, document.root(), None, &mut processes);
    document.truncated_by_limit = truncated;
    document.processes_by_node = processes;
    Ok(document)
}

pub(crate) fn read(text: &str) -> Result<Value, ParseError> {
    let text = text.trim_start_matches('\u{feff}').trim();
    if text.is_empty() {
        return Err(ParseError::NotJson("input was empty".into()));
    }
    if nesting(text) > MAX_DEPTH {
        return Err(ParseError::NotJson("it is nested too deeply".into()));
    }
    let mut deserializer = serde_json::Deserializer::from_str(text);
    // Safe to lift because the depth has just been checked.
    deserializer.disable_recursion_limit();
    Value::deserialize(&mut deserializer)
        .and_then(|value| deserializer.end().map(|()| value))
        .map_err(|error| ParseError::NotJson(error.to_string()))
}

/// How deep the brackets go, ignoring those inside strings.
fn nesting(text: &str) -> usize {
    let (mut depth, mut deepest) = (0usize, 0);
    let (mut in_string, mut escaped) = (false, false);
    for byte in text.bytes() {
        if in_string {
            match byte {
                _ if escaped => escaped = false,
                b'\\' => escaped = true,
                b'"' => in_string = false,
                _ => {}
            }
            continue;
        }
        match byte {
            b'"' => in_string = true,
            b'{' | b'[' => {
                depth += 1;
                deepest = deepest.max(depth);
            }
            b'}' | b']' => depth = depth.saturating_sub(1),
            _ => {}
        }
    }
    deepest
}

fn triggers(object: &Object) -> Vec<TriggerReport> {
    let entries = object.get("Triggers").and_then(Value::as_array);
    entries
        .into_iter()
        .flatten()
        .filter_map(Value::as_object)
        .map(|fields| TriggerReport {
            name: json::get_text(fields, "Trigger Name").unwrap_or_else(|| "trigger".into()),
            constraint: json::get_text(fields, "Constraint Name"),
            relation: json::get_text(fields, "Relation").unwrap_or_default(),
            time: json::get_number(fields, "Time").unwrap_or(0.0),
            calls: json::get_number(fields, "Calls").unwrap_or(0.0),
        })
        .filter(|trigger| trigger.calls > 0.0 || trigger.time > 0.0)
        .collect()
}

/// The settings that are not at their defaults, by name.
fn settings(object: &Object) -> Vec<(String, String)> {
    let settings = object.get("Settings").and_then(Value::as_object);
    settings
        .into_iter()
        .flatten()
        .map(|(name, value)| (name.clone(), json::display(value)))
        .collect()
}

/// Adds a node and its subtree in printed order, and returns its id.
fn build(object: &Object, parent: Option<usize>, depth: usize, nodes: &mut Vec<PlanNode>) -> usize {
    let id = nodes.len();
    let text = |key: &str| json::get_text(object, key);
    let node_type = text("Node Type").unwrap_or_else(|| "Unknown".into());
    let kind = NodeKind::new(&node_type, text("Strategy").as_deref());
    let mut raw = Object::new();
    for (key, value) in object.iter().filter(|(key, _)| *key != "Plans") {
        raw.insert(key.clone(), value.clone());
    }

    nodes.push(PlanNode {
        id,
        parent,
        children: Vec::new(),
        end: id + 1,
        depth,
        metrics: metrics(object, &node_type),
        node_type,
        kind,
        raw,
        relation_name: text("Relation Name"),
        schema_name: text("Schema"),
        alias: text("Alias"),
        index_name: text("Index Name"),
        cte_name: text("CTE Name"),
        function_name: text("Function Name"),
        subplan_name: text("Subplan Name"),
        parent_relationship: text("Parent Relationship"),
        join_type: text("Join Type"),
        parallel_aware: match object.get("Parallel Aware") {
            Some(Value::String(word)) => {
                ["true", "t", "yes", "on", "1"].contains(&word.to_lowercase().as_str())
            }
            Some(value) => json::number(value).is_some_and(|n| n != 0.0),
            None => false,
        },
    });

    let plans = object.get("Plans").and_then(Value::as_array);
    for child in plans.into_iter().flatten().filter_map(Value::as_object) {
        let child = build(child, Some(id), depth + 1, nodes);
        nodes[id].children.push(child);
    }
    nodes[id].end = nodes.len();
    id
}

/// What one node says about itself. The exclusive figures need the whole tree
/// and are filled in by `attribution`.
fn metrics(object: &Object, node_type: &str) -> NodeMetrics {
    let number = |key: &str| json::get_number(object, key);
    let integer = |key: &str| json::get_integer(object, key);

    let loops = number("Actual Loops").unwrap_or(1.0);
    let plan_rows = number("Plan Rows").unwrap_or(0.0);
    let actual_rows = number("Actual Rows");

    // One key before Postgres 17, split by buffer type since.
    let read_times: Vec<f64> = [
        "I/O Read Time",
        "Shared I/O Read Time",
        "Local I/O Read Time",
    ]
    .into_iter()
    .filter_map(number)
    .collect();

    let mut metrics = NodeMetrics {
        actual_loops: loops,
        // Reported per loop. Below a Gather this sums the workers, which is what
        // ranking work calls for.
        inclusive_time: number("Actual Total Time").map(|time| time * loops),
        plan_rows,
        actual_rows,
        total_actual_rows: actual_rows.map(|rows| rows * loops),
        plan_width: integer("Plan Width").unwrap_or(0),
        startup_cost: number("Startup Cost").unwrap_or(0.0),
        total_cost: number("Total Cost").unwrap_or(0.0),
        buffers: BufferUsage {
            shared_hit: integer("Shared Hit Blocks").unwrap_or(0),
            shared_read: integer("Shared Read Blocks").unwrap_or(0),
            shared_dirtied: integer("Shared Dirtied Blocks").unwrap_or(0),
            shared_written: integer("Shared Written Blocks").unwrap_or(0),
            local_hit: integer("Local Hit Blocks").unwrap_or(0),
            local_read: integer("Local Read Blocks").unwrap_or(0),
            local_dirtied: integer("Local Dirtied Blocks").unwrap_or(0),
            local_written: integer("Local Written Blocks").unwrap_or(0),
            temp_read: integer("Temp Read Blocks").unwrap_or(0),
            temp_written: integer("Temp Written Blocks").unwrap_or(0),
        },
        io_read_time: (!read_times.is_empty()).then(|| read_times.iter().sum()),
        workers_planned: integer("Workers Planned"),
        workers_launched: integer("Workers Launched"),
        rows_removed_by_filter: number("Rows Removed by Filter"),
        rows_removed_by_join_filter: number("Rows Removed by Join Filter"),
        rows_removed_by_index_recheck: number("Rows Removed by Index Recheck"),
        heap_fetches: number("Heap Fetches"),
        sort_method: json::get_text(object, "Sort Method"),
        sort_space_used_kb: number("Sort Space Used"),
        sort_space_type: json::get_text(object, "Sort Space Type"),
        hash_batches: integer("Hash Batches"),
        original_hash_batches: integer("Original Hash Batches"),
        peak_memory_usage_kb: number("Peak Memory Usage"),
        ..NodeMetrics::default()
    };

    // Both figures are per loop, so neither is scaled. Nothing to compare when
    // the node never ran, when it makes a bitmap and counts no rows, or when
    // COSTS was off and there is no estimate.
    let is_rowless = matches!(node_type, "BitmapAnd" | "BitmapOr");
    if let Some(actual) = actual_rows {
        if metrics.was_executed() && !is_rowless && object.contains_key("Plan Rows") {
            let (estimated, observed) = (plan_rows.max(1.0), actual.max(1.0));
            metrics.estimate_was_low = observed > estimated;
            metrics.estimation_factor = Some(if metrics.estimate_was_low {
                observed / estimated
            } else {
                estimated / observed
            });
        }
    }
    metrics
}

/// Records what a `LIMIT` may have stopped early: everything beneath it down to
/// the first node that reads its whole input regardless.
fn mark_truncated(
    document: &ExplainDocument,
    node: &PlanNode,
    below_limit: bool,
    truncated: &mut HashSet<usize>,
) {
    if below_limit {
        truncated.insert(node.id);
    }
    let reaches_children =
        (below_limit || node.kind == NodeKind::Limit) && !node.kind.is_blocking();
    for child in document.children(node).filter(|c| !c.is_init_plan()) {
        let stops_early = reaches_children || stops_early(document, node, child);
        mark_truncated(document, child, stops_early, truncated);
    }
    // An InitPlan is not fed through the node it is printed under. A scalar one
    // runs to its end, and one for an EXISTS stops at its first row: that is the one
    // that has no columns. A CTE is pulled by the scans that read it, so it stops
    // early only if every one of them does.
    for plan in document.children(node).filter(|c| c.is_init_plan()) {
        let mut readers = plan
            .defined_cte_name()
            .into_iter()
            .flat_map(|name| {
                document.subtree(node).iter().filter(move |n| {
                    n.kind == NodeKind::CteScan && n.cte_name.as_deref() == Some(name)
                })
            })
            .peekable();
        let is_exists = plan.defined_cte_name().is_none()
            && json::get_number(&plan.raw, "Plan Width") == Some(0.0);
        let stops_early = is_exists
            || readers.peek().is_some() && readers.all(|reader| truncated.contains(&reader.id));
        mark_truncated(document, plan, stops_early, truncated);
    }
}

/// Whether a node leaves off reading a child once it has what it needs, with no
/// `LIMIT` in the query to say so.
fn stops_early(document: &ExplainDocument, node: &PlanNode, child: &PlanNode) -> bool {
    match node.kind {
        // Once either side has run out, nothing in the other can match.
        NodeKind::MergeJoin => true,
        // One match answers the question.
        NodeKind::NestedLoop => {
            document
                .inner_child(node)
                .is_some_and(|it| it.id == child.id)
                && (matches!(node.join_type.as_deref(), Some("Semi" | "Anti"))
                    || json::get_text(&node.raw, "Inner Unique").as_deref() == Some("true"))
        }
        _ => {
            child.parent_relationship.as_deref() == Some("SubPlan")
                && child
                    .subplan_name
                    .as_ref()
                    .is_some_and(|name| node.mentions(&format!("EXISTS({name})")))
        }
    }
}

/// Records how many processes ran each node beneath a `Gather`. The `Gather`
/// itself runs in the leader and is left out.
fn mark_parallel(
    document: &ExplainDocument,
    node: &PlanNode,
    processes: Option<i64>,
    parallel: &mut HashMap<usize, i64>,
) {
    if let Some(processes) = processes {
        parallel.insert(node.id, processes);
    }
    for child in document.children(node) {
        let mut below = processes;
        // An InitPlan of a Gather runs in the leader, before the workers start.
        if node.kind.is_gather() && processes.is_none() && !child.is_init_plan() {
            // Each process runs the child once per run of the Gather, so its
            // loops count them, and whether the leader took part.
            let runs = node.metrics.actual_loops.max(1.0);
            below = Some(((child.metrics.actual_loops / runs) as i64).max(1));
        }
        mark_parallel(document, child, below, parallel);
    }
}
