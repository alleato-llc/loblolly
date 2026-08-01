# Architecture

What every implementation of Loblolly has to agree on, and what it is free to
decide for itself.

## The boundary

There are two halves, and the line between them is worth taking seriously
because it is where a second implementation would reuse the most thinking.

**The engine** turns `EXPLAIN` JSON into an opinion. Parsing, the plan model,
derived per-node metrics, the diagnostic rules, the metric and node
vocabularies, tidy-tree layout geometry, and the SQL lexer used for linking.
None of it touches a UI framework or a database driver.

**The host** connects to Postgres, runs the statement, and draws the result. It
decides nothing about what a plan *means*.

In the Swift implementation those are `swift/Engine/` (a SwiftPM package) and
`swift/App/`. `swift test` runs the engine with no Xcode, no driver and no
window server, which is what keeps the boundary honest rather than aspirational.

## Data flow

```
SQL text
   │
   ├─► host: EXPLAIN (ANALYZE, BUFFERS, VERBOSE, SETTINGS, FORMAT JSON)
   │        inside a transaction that is always rolled back
   ▼
EXPLAIN JSON
   │
   ├─► parse            → plan tree + per-node derived metrics
   ├─► diagnose         → ranked findings
   ├─► summarise        → prose
   ├─► lay out          → tidy-tree geometry
   └─► link             → plan nodes ↔ ranges in the SQL text
   ▼
host renders
```

## Facts a port must get right

These are the things that are easy to get subtly wrong, and where a second
implementation disagreeing with the first means one of them has a bug.

**Exclusive time, not inclusive.** A node's own cost is
`Actual Total Time × Actual Loops` minus the same figure summed over its
children, clamped at zero. Ranking by inclusive time just re-ranks by depth.

**Shares are of total work, not wall time.** Below a `Gather`, Postgres reports
per-worker averages, so multiplying by loops sums worker time while the clock
does not. Dividing by execution time makes a parallel plan's shares total well
over 100%. Divide by the summed exclusive times instead; for a serial plan the
two are identical.

**`Actual Loops` means two different things.** Inside a `Gather` subtree it
counts *processes* that ran the node once each, and the reported rows and times
are per-process averages. Everywhere else it counts genuine re-execution. The
number looks the same; a port that conflates them will report nonsense on one
or the other.

**A `LIMIT` only reaches as far as the first blocking node.** Nodes under a
limit legitimately produce fewer rows than estimated, so that gap is not a
planner error — but a `Sort`, `Hash`, `HashAggregate`, `Aggregate`,
`Materialize`, `WindowAgg`, `SetOp` or `RecursiveUnion` must consume its whole
input regardless. (Incremental Sort and GroupAggregate emit per group and Merge
Join streams, so a limit above them *does* propagate down.)
Everything below such a node runs to completion and its estimates are fair to
judge.

**Estimation error is per-loop.** `Plan Rows` and `Actual Rows` are both
per-iteration figures. Neither is scaled by loops before comparing.

**Query links are offsets, so they expire.** The plan↔SQL mapping is character
ranges into one exact string. The moment the query changes they address text
that has moved, and applying them anyway highlights half-tokens and empty
spans. Make the link index carry the text it was built from and return nothing
for any other — a rule that lives in the type is one a caller cannot forget.

**A saved plan needs its query.** Half of what the tool shows comes from the
pairing, so a plan saved alone reopens linked to whatever is in the editor.
Store the statement under the top-level `Query Text` key: that is what
`auto_explain` writes, so saved files are shaped like plans Postgres itself
produces, and `auto_explain` output opens with its query already attached.

## Diagnostics

Seventeen rules, ranked by severity (`info`, `low`, `moderate`, `high`,
`critical`). Thresholds are one implementation's judgement, not part of the
contract — but a port that ships wildly different ones is a different tool.

| Rule | Fires when |
|---|---|
| `hotspot` | a node is ≥25% of the plan's work, ≥1ms, and the plan has >1 node |
| `rowMisestimate` | estimate off ≥10× on ≥100 rows, and the LIMIT rules do not excuse it |
| `sequentialScan` | a seq scan reads ≥10k rows and discards ≥90% |
| `diskSort` | `Sort Method` contains "external" |
| `hashSpill` | `Hash Batches` > 1 |
| `tempFiles` | temp blocks written with no sort or hash spill to explain them |
| `heapFetches` | an index-only scan hits the heap for ≥10% of rows |
| `lossyBitmap` | `Rows Removed by Index Recheck` > 0 |
| `nestedLoopBlowup` | inner side re-run ≥10k times and costing real time |
| `filterDiscard` | a non-scan node discards ≥90% of ≥10k rows |
| `joinFilterDiscard` | `Rows Removed by Join Filter` ≥ 10k |
| `parallelShortfall` | fewer workers launched than planned |
| `ioBound` | ≥1000 blocks read and ≥30% of the node's time spent waiting |
| `memoizeIneffective` | hit ratio <50% over ≥1000 lookups |
| `planningDominates` | planning time exceeds execution and is >5ms |
| `triggerOverhead` | triggers are ≥10% of runtime |
| `jitOverhead` | JIT compilation is ≥20% of runtime |
| `noAnalyze` | the plan has no measurements at all |

Rules stay quiet on small numbers by design. A healthy plan should produce an
empty list, not a wall of technically-true trivia.

## Metrics vocabulary

Grouped by phase of query processing, because that is what makes a plan
readable: what the planner **predicted**, what the executor **measured**, and
whether the prediction was **right**. Then memory, data access, parallelism.

Two entries are worth calling out because their meaning depends on the node,
not just the metric:

- **Self time** is real work on a `Sort` or a scan, and pure plumbing on a
  `Limit`, `Gather` or `Result` — where it is near zero by construction and
  carries no signal.
- **Estimated cost** is in planner units. It is not milliseconds and does not
  convert to them; it is only meaningful against sibling nodes in the same plan.

## Themes

See [PALETTE.md](PALETTE.md).

## Safety

`EXPLAIN ANALYZE` genuinely executes its statement. Every run must therefore be
wrapped in a transaction that is always rolled back — that is what makes it safe
to analyze an `UPDATE` or a `DELETE`. A statement timeout should bound a runaway
query. Both belong in the host.
