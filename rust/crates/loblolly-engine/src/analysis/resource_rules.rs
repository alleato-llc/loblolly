//! Rules about memory, disk, caches and workers.

use super::diagnostic::{Diagnostic, RuleId, Severity};
use super::rule_settings::RuleLimit;
use crate::format::{blocks, duration, kilobytes, percent, rows};
use crate::model::document::ExplainDocument;
use crate::model::kind::NodeKind;
use crate::model::node::PlanNode;

const BLOCKS_IN_A_MEGABYTE: f64 = 128.0;

pub fn findings(node: &PlanNode, document: &ExplainDocument) -> Vec<Diagnostic> {
    [
        disk_sort(node, document),
        hash_spill(node),
        temp_files(node, document),
        heap_fetches(node, document),
        lossy_bitmap(node),
        parallel_shortfall(node),
        io_bound(node, document),
        memoize(node, document),
    ]
    .into_iter()
    .flatten()
    .collect()
}

fn severity(is_worse: bool, worse: Severity, otherwise: Severity) -> Severity {
    if is_worse {
        worse
    } else {
        otherwise
    }
}

fn disk_sort(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let method = metrics.sort_method.as_ref()?;
    if !method.to_lowercase().contains("external") {
        return None;
    }
    let spilled = metrics.sort_space_used_kb.unwrap_or(0.0);
    let place = metrics
        .sort_space_type
        .as_deref()
        .unwrap_or("disk")
        .to_lowercase();
    Some(
        Diagnostic::new(
            RuleId::DiskSort,
            severity(spilled >= 50_000.0, Severity::High, Severity::Moderate),
            format!("Sort spilled to disk ({})", kilobytes(spilled)),
            format!(
                "Sort method was \"{method}\" using {} of {place}. Sorting the same rows in memory \
                 takes more than that, because each one carries overhead that the on-disk form \
                 leaves out.",
                kilobytes(spilled)
            ),
        )
        .advise(format!(
            "Raise work_mem for this query (SET LOCAL work_mem = '{}'), or reduce the number of \
             rows reaching the sort.",
            suggested_work_mem(node, document, spilled)
        )),
    )
}

/// A work_mem that should hold this sort in memory.
///
/// The size on disk is not the answer: in memory every row also carries a
/// pointer, a cached key and an allocation header, measured at around 50 bytes
/// on Postgres 17.
fn suggested_work_mem(node: &PlanNode, document: &ExplainDocument, spilled_kb: f64) -> String {
    // work_mem is per process and per run, so this stays per loop. The sort's own
    // row count is short if a LIMIT stopped it being read.
    let input = document
        .first_input(node)
        .and_then(|input| input.metrics.total_actual_rows)
        .unwrap_or(0.0);
    let rows = node
        .metrics
        .actual_rows
        .unwrap_or(0.0)
        .max(input / node.metrics.actual_loops.max(1.0));
    let megabytes = (spilled_kb + rows * 64.0 / 1_024.0) / 1_024.0;
    // The next power of two, which is how people set it.
    let mut target = 4.0;
    while target < megabytes {
        target *= 2.0;
    }
    if target >= 1_024.0 {
        format!("{}GB", target / 1_024.0)
    } else {
        format!("{target}MB")
    }
}

fn hash_spill(node: &PlanNode) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let batches = metrics.hash_batches.filter(|&batches| batches > 1)?;
    let original = metrics.original_hash_batches.unwrap_or(batches);
    let peak = kilobytes(metrics.peak_memory_usage_kb.unwrap_or(0.0));
    // Splitting further while running means the memory estimate was wrong and not
    // merely tight.
    let grew = original < batches;
    let detail = if grew {
        format!(
            "Started with {original} batch(es) and grew to {batches} during execution, so the hash \
             table was rebuilt on the fly. Peak memory was {peak}."
        )
    } else {
        format!(
            "The hash table did not fit in work_mem and was partitioned into {batches} batches. \
             Peak memory was {peak}."
        )
    };
    Some(
        Diagnostic::new(
            RuleId::HashSpill,
            severity(grew, Severity::High, Severity::Moderate),
            format!("Hash spilled to disk across {batches} batches"),
            detail,
        )
        .advise(
            "Raise work_mem so the hash fits in one batch, or reduce the row count on the build \
             side of the join.",
        ),
    )
}

/// Temporary files that no spill already reported explains.
fn temp_files(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let spilled = |node: &PlanNode| node.metrics.hash_batches.unwrap_or(1) > 1;
    let own = node.metrics.exclusive_buffers;
    // The batches belong to the Hash, but it is the join above it that writes the
    // other side out to match them.
    let explained =
        node.metrics.sort_method.is_some() || spilled(node) || document.children(node).any(spilled);
    let least = document.rules.limit(RuleLimit::TempMegabytes) * BLOCKS_IN_A_MEGABYTE;
    if (own.temp_written as f64) < least || explained {
        return None;
    }
    let size = blocks(own.temp_written);
    Some(
        Diagnostic::new(
            RuleId::TempFiles,
            severity(
                own.temp_written >= 10_000,
                Severity::Moderate,
                Severity::Low,
            ),
            format!("{} wrote {size} of temporary files", node.label()),
            format!(
                "Temp blocks: {} read, {} written. Work that does not fit in memory is being \
                 staged on disk.",
                own.temp_read, own.temp_written
            ),
        )
        .advise("Raise work_mem, or reduce the volume reaching this node."),
    )
}

fn heap_fetches(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let least = document.rules.limit(RuleLimit::HeapFetches);
    let fetches = metrics.heap_fetches.filter(|&n| n >= least)?;
    if node.kind != NodeKind::IndexOnlyScan {
        return None;
    }
    // Heap Fetches is a total where row counts are per loop, and it counts rows
    // the filter went on to discard.
    let per_loop = metrics.actual_rows.unwrap_or(metrics.plan_rows)
        + metrics.rows_removed_by_filter.unwrap_or(0.0)
        + metrics.rows_removed_by_index_recheck.unwrap_or(0.0);
    let read = (per_loop * metrics.actual_loops).max(1.0);
    let ratio = fetches / read;
    if ratio < document.rules.limit(RuleLimit::HeapFetchShare) {
        return None;
    }
    let relation = node.qualified_relation();
    Some(
        Diagnostic::new(
            RuleId::HeapFetches,
            severity(ratio >= 0.5, Severity::Moderate, Severity::Low),
            format!(
                "Index-only scan fell back to the heap for {} of rows",
                percent(ratio.min(1.0))
            ),
            format!(
                "{} heap fetches against {} rows read. The visibility map is stale, so the scan \
                 had to read table pages to check row visibility.",
                rows(fetches),
                rows(read)
            ),
        )
        .advise(format!(
            "VACUUM {} to refresh the visibility map.",
            relation.as_deref().unwrap_or("the table")
        )),
    )
}

/// Rows removed by a recheck are not evidence on their own: trigram, GiST and
/// similar indexes always recheck, however exact the bitmap was.
fn lossy_bitmap(node: &PlanNode) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let pages = node.raw_number("Lossy Heap Blocks").filter(|&n| n > 0.0)?;
    let recheck = metrics
        .across_loops(metrics.rows_removed_by_index_recheck)
        .filter(|&n| n > 0.0)?;
    Some(
        Diagnostic::new(
            RuleId::LossyBitmap,
            severity(recheck >= 100_000.0, Severity::Moderate, Severity::Low),
            format!("Bitmap scan went lossy, rechecking {} rows", rows(recheck)),
            format!(
                "The bitmap outgrew work_mem and degraded to page granularity on {} pages, so \
                 every row on them had to be re-tested. {} rows were discarded by that recheck.",
                rows(pages),
                rows(recheck)
            ),
        )
        .advise("Raise work_mem so the bitmap can stay exact."),
    )
}

fn parallel_shortfall(node: &PlanNode) -> Option<Diagnostic> {
    let planned = node.metrics.workers_planned?;
    let launched = node.metrics.workers_launched?;
    if launched >= planned {
        return None;
    }
    Some(
        Diagnostic::new(
            RuleId::ParallelShortfall,
            severity(launched == 0, Severity::Moderate, Severity::Low),
            format!("Only {launched} of {planned} parallel workers started"),
            format!(
                "The plan was costed assuming {planned} workers. Running with {launched} means the \
                 real cost is higher than the planner assumed."
            ),
        )
        .advise(
            "Other sessions were using the worker pool. Raise max_parallel_workers / \
             max_worker_processes if this is persistent.",
        ),
    )
}

fn io_bound(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    let metrics = &node.metrics;
    let read = metrics.exclusive_buffers.total_read();
    let waited = metrics.exclusive_io_read_time.filter(|&time| time > 0.0)?;
    let own = metrics.exclusive_time.filter(|&time| time > 0.0)?;
    let share = waited / own;
    if (read as f64) < document.rules.limit(RuleLimit::IoBlocks)
        || share < document.rules.limit(RuleLimit::IoShare)
    {
        return None;
    }
    Some(
        Diagnostic::new(
            RuleId::IoBound,
            severity(share >= 0.6, Severity::Moderate, Severity::Low),
            format!(
                "{} spent {} of its time on disk reads",
                node.label(),
                percent(share.min(1.0))
            ),
            format!(
                "Read {} from outside shared buffers, waiting {}.",
                blocks(read),
                duration(waited)
            ),
        )
        .advise(
            "The data is not cached. A larger shared_buffers, or a warm cache, would remove this \
             wait.",
        ),
    )
}

fn memoize(node: &PlanNode, document: &ExplainDocument) -> Option<Diagnostic> {
    if node.kind != NodeKind::Memoize {
        return None;
    }
    let hits = node.raw_number("Cache Hits").unwrap_or(0.0);
    let misses = node.raw_number("Cache Misses").unwrap_or(0.0);
    let ratio = hits / (hits + misses);
    if hits + misses < document.rules.limit(RuleLimit::MemoizeLookups)
        || ratio >= document.rules.limit(RuleLimit::MemoizeHitRatio)
    {
        return None;
    }
    Some(
        Diagnostic::new(
            RuleId::MemoizeIneffective,
            Severity::Low,
            format!("Memoize hit ratio is only {}", percent(ratio)),
            format!(
                "{} hits against {} misses. The cache is costing more to maintain than it saves.",
                rows(hits),
                rows(misses)
            ),
        )
        .advise(
            "Distinct-value estimates on the cache key are probably wrong. ANALYZE the tables \
             the key comes from, on the outer side of the join.",
        ),
    )
}
