# Architecture

What every implementation of Loblolly has to agree on, and what it is free to
decide for itself.

## The boundary

There are two halves, and the line between them is worth taking seriously
because it is where a second implementation would reuse the most thinking.

**The engine** turns `EXPLAIN` JSON into an opinion. Parsing, the plan model,
derived per-node metrics, the diagnostic rules, the metric and node
vocabularies, tidy-tree layout geometry, the SQL lexer used for linking, and
the smaller text jobs that turn out to be domain work in disguise: archiving a
plan with its query, folding the document into an outline, classifying what a
statement does to the surrounding transaction, parsing console commands. None
of it touches a UI framework or a database driver.

**The host** connects to Postgres, runs the statement, and draws the result. It
decides nothing about what a plan *means*.

In the Swift implementation those are `swift/Engine/` (a SwiftPM package), and two
hosts, `swift/App/` and `swift/Terminal/`, which share `swift/Postgres/` for the
connection. `swift test` runs the engine with no Xcode, no driver and no
window server, which is what keeps the boundary honest rather than aspirational.

In the Rust implementation they are the crates `loblolly-engine`, which depends
only on a JSON parser, and `loblolly-postgres` with `loblolly-cli` on top.
`scripts/parity.py` runs both implementations on the same plans and compares
what they print.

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
   ├─► link             → plan nodes ↔ ranges in the SQL text
   └─► outline          → the document as a foldable tree
   ▼
host renders
```

The rule of thumb for what belongs where: if getting it wrong would make two
implementations *disagree about a plan*, it is engine work. Sorting a
dictionary for display sounds like presentation and is not — a dictionary has
no order, so somebody has to choose one, and that choice should not be made
twice.

## Facts a port must get right

These are the things that are easy to get subtly wrong, and where a second
implementation disagreeing with the first means one of them has a bug.

**Exclusive time, not inclusive.** A node's own cost is
`Actual Total Time × Actual Loops` minus the same figure summed over its
children, clamped at zero. Ranking by inclusive time just re-ranks by depth.

**An InitPlan's time is not where it is printed.** `EXPLAIN` lists a CTE or an
uncorrelated subquery under the node it is attached to, but it runs when its
result is first needed, so its time is inside whichever node asked. Subtract it
from there: the CTE Scan, or the node whose expressions mention `(InitPlan 1)`
— or the `Gather` above that node, which evaluates it for its workers.
Subtracting it from the printed parent counts it twice. On a serial plan the
exclusive times must add up to the root's inclusive time, which makes this easy
to test. The same goes for buffers and I/O time.

**Know which counts are totals.** `Actual Rows` and every `Rows Removed by …`
are averages per loop. `Heap Fetches`, `Exact`/`Lossy Heap Blocks` and all
buffer counts are totals. A threshold on rows read has to compare totals, or it
misses the small scan that ran a thousand times.

**Shares are of total work, not wall time.** Below a `Gather`, Postgres reports
per-worker averages, so multiplying by loops sums worker time while the clock
does not. Dividing by execution time makes a parallel plan's shares total well
over 100%. Divide by the summed exclusive times instead; for a serial plan the
two are identical.

**Times are rounded to a microsecond per loop.** `Actual Total Time` has three
decimals, so an indexed lookup that takes less than half a microsecond is printed
as 0.000 however often it ran. 200,000 of them, measured at around 100 ms, came out
as nothing, and subtraction leaves that time with the nested loop above. So
`nestedLoopBlowup` can stay silent and `hotspot` blame the join. The plan does not
hold what would put it right; do not guess at it.

**`Actual Loops` means two different things.** Inside a `Gather` subtree it
counts *processes* that ran the node once each, and the reported rows and times
are per-process averages. Everywhere else it counts genuine re-execution. The
number looks the same; a port that conflates them will report nonsense on one
or the other. The two combine: the inner side of a nested loop beneath a
`Gather` re-runs in every process, and its loops are the sum.

**A `LIMIT` only reaches as far as the first blocking node.** Nodes under a
limit legitimately produce fewer rows than estimated, so that gap is not a
planner error — but a `Sort`, `Hash`, `HashAggregate`, `Aggregate`,
or `SetOp` must consume its whole input regardless. Incremental Sort and
GroupAggregate emit per group, Merge Join streams, and so do three that sound as
if they block: `Materialize` stores rows as they are asked for, `WindowAgg` reads
no further than its frame needs, and `RecursiveUnion` hands over rows as it finds
them. A limit above any of those *does* propagate down. A CTE stops early only if
every scan that reads it does; other InitPlans are out of a limit's reach.
Everything below such a node runs to completion and its estimates are fair to
judge.

**Other things stop a node early too, with no `LIMIT` to say so.** A Merge Join
stops when either side runs out. A Nested Loop leaves its inner side after one match
if it is a semi or anti join or says `Inner Unique`. An `EXISTS` stops at its first
row: as a SubPlan it is mentioned as `EXISTS(SubPlan 1)`, and as an InitPlan it is
the one whose `Plan Width` is 0. All are excused as below a limit.

**Finding nothing is not a planner error.** A planner cannot know that a value is
missing, so when the statement returns no rows (a write: when it is given none), a
node that returned none is not reported for having been expected to.

**Estimation error is per-loop.** `Plan Rows` and `Actual Rows` are both
per-iteration figures. Neither is scaled by loops before comparing. Three cases
have nothing to compare: a node with 0 loops never ran, `BitmapAnd` and
`BitmapOr` always report 0 rows, and `COSTS OFF` leaves no estimate.

**A stage ends where a node has to finish first.** Cut the tree at the children
that are a `Sort`, `Hash`, `HashAggregate`, `Aggregate` or `SetOp`, at whatever a
`Bitmap Heap Scan` reads, and at every InitPlan. Each node is then in exactly one
stage, so stage shares total what node shares do. Number them in the order they
finish: InitPlans first, a hash join's inner side before its outer, otherwise as
printed. Two limits to be honest about. A CTE is filled as it is read, so its
stage overlaps its reader. And the order of two hash builds is the usual one, not
a recorded one: Postgres may fetch a first outer row before building. `EXPLAIN`
has no timeline to check against.

**The steps before planning are not in the plan.** `Planning Time` leaves out
parse, analyse and rewrite. Postgres reports those as `LOG` messages when
`log_parser_stats` is on. Send `PREPARE x AS …` and use the last message of each
kind, because the `PREPARE` itself is analysed and rewritten first. `EXPLAIN`
will not do: it does not report the inner statement's rewrite. Use a separate
session, so that neither measurement warms the caches for the other.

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

Nineteen rules, ranked by severity (`info`, `low`, `moderate`, `high`,
`critical`). The limits below are the defaults; see [Settings](#settings). They are one implementation's judgement, not part of the
contract — but a port that ships wildly different ones is a different tool.

Within a severity, findings are ordered by the share of the plan's work they are
about. The same finding on several partitions of one table is one finding. A
hotspot is never worse than moderate and never affects the overall verdict:
something always does most of the work, including in a plan that could not be
better. An overestimate is never worse than moderate either; underestimates are
the direction that does damage. Rows below are totals across loops.

| Rule | Fires when |
|---|---|
| `hotspot` | a node is ≥25% of the plan's work, ≥1ms, the plan has >1 node and the run took ≥10ms |
| `rowMisestimate` | estimate off ≥10× on ≥100 rows, and the LIMIT rules do not excuse it |
| `sequentialScan` | a seq scan reads ≥10k rows and discards ≥90% |
| `growingScan` | a seq scan too small for `sequentialScan` reads ≥1000 rows in one run and discards ≥99% |
| `diskSort` | `Sort Method` contains "external" |
| `hashSpill` | `Hash Batches` > 1 |
| `tempFiles` | ≥1MB of temp blocks written with no sort or hash spill, here or in a hash just beneath, to explain them |
| `heapFetches` | an index-only scan hits the heap ≥1000 times, for ≥10% of rows |
| `lossyBitmap` | `Lossy Heap Blocks` > 0 and a recheck removed rows (some indexes recheck even an exact bitmap) |
| `nestedLoopBlowup` | inner side re-run ≥10k times and costing real time |
| `filterDiscard` | any node but a seq scan discards ≥10k rows and ≥90% of what it reads |
| `joinFilterDiscard` | `Rows Removed by Join Filter` ≥ 10k |
| `parallelShortfall` | fewer workers launched than planned |
| `ioBound` | ≥1000 blocks read and ≥30% of the node's own time spent waiting on its own reads |
| `memoizeIneffective` | hit ratio <50% over ≥1000 lookups |
| `planningDominates` | planning time exceeds execution and is >5ms, and execution took ≥1ms |
| `triggerOverhead` | triggers are ≥10% of a runtime of ≥10ms |
| `jitOverhead` | JIT compilation is ≥20% of a runtime of ≥10ms |
| `noAnalyze` | the plan has no measurements at all |

Rules stay quiet on small numbers by design. A healthy plan should produce an
empty list, not a wall of technically-true trivia. `growingScan` is the one that
speaks of a plan that is fast today, and it is never worse than low.

`ANALYZE` is not the advice for a function's rows. The planner goes by the `ROWS`
that the function declares, 1,000 by default, so where no table is below the node the
advice is `ALTER FUNCTION … ROWS`, and none for one in `pg_catalog`.

### Suggested indexes

`sequentialScan`, `growingScan` and `filterDiscard` come with a `CREATE INDEX` when
one can be read out of the node's conditions: columns compared for equality first, in
the order they appear, then the first with a range. Only what an ordinary index
serves counts. `OR`, a function of a column, a cast other than to `text` (which is how
a `varchar` is compared) and a comparison with the same row give nothing, and a
partition gives nothing because the plan does not name its table.

It is a candidate. A plan does not know the table's other queries, how often it is
written to, or which column is the more selective.

`triggerOverhead` names the foreign key and its index when the host has asked the
server which keys have none. A plan does not say.

### Settings

People can turn a rule off and move the point where it starts to fire. The format is
shared, so that one file gives the same findings in every implementation:

```json
{
  "off": ["jitOverhead"],
  "shortQueryMs": 50,
  "heapFetches": { "minFetches": 5000 }
}
```

| Rule | Limits, and what they start as |
|---|---|
| `hotspot` | `minShare` 0.25, `minMs` 1 |
| `rowMisestimate` | `minFactor` 10, `minRows` 100 |
| `sequentialScan` | `minRows` 10000, `minDiscardedShare` 0.9 |
| `growingScan` | `minRows` 1000, `minDiscardedShare` 0.99 |
| `tempFiles` | `minMegabytes` 1 |
| `heapFetches` | `minFetches` 1000, `minShare` 0.1 |
| `nestedLoopBlowup` | `minRepeats` 10000 |
| `filterDiscard` | `minRows` 10000, `minDiscardedShare` 0.9 |
| `joinFilterDiscard` | `minRows` 10000 |
| `ioBound` | `minBlocks` 1000, `minShare` 0.3 |
| `memoizeIneffective` | `minLookups` 1000, `maxHitShare` 0.5 |
| `planningDominates` | `minMs` 5, `minExecutionMs` 1 |
| `triggerOverhead` | `minShare` 0.1 |
| `jitOverhead` | `minShare` 0.2 |

The other five have no limit and can only be turned off. `shortQueryMs`, 10 to start
with, silences the three rules about shares of runtime on runs shorter than that;
0 silences none.

What makes a finding low, moderate or high is not a setting. It decides the order of
the findings and the verdict on the plan, and "High" has to mean the same in
everyone's report. Nor is anything that keeps a rule correct, such as what a `LIMIT`
excuses.

- **Everything goes by the settings, or nothing does.** A node's badge, the summary
  and the metrics judge by the same limits as the findings.
- **The engine applies them, not the screen.** They travel with the parsed plan. A
  limit is read inside its rule, so a lower one can find what was not found before. A
  rule that is off has its findings dropped before they are ranked and summed up, so
  the summary and the verdict do not count them. `hotspot` and `rowMisestimate` also
  decide badges and figures, and are off there too.
- **Off means quiet, not handed on.** `tempFiles` leaves out files that a sort or hash
  spill explains, and it goes by the plan, not by whether `diskSort` or `hashSpill` is
  on. Turning one of those off does not bring the same spill back under another name.
- **A mistake is an error.** A misspelled rule that was passed over would look like a
  rule that does not work.
- **Say so when they are not the defaults**, next to the findings. Otherwise two people
  who see different things in one plan cannot tell why.

The usual place is `$XDG_CONFIG_HOME/loblolly/rules.json`, or `~/.config/…` without
that. The command-line tools and the apps share it. The Mac app looks in `~/.config`
only, because its sandbox lets it into that one folder.

A tool that runs once stops at a mistake in the file. An app goes on with the defaults
and says so, and does not write over the file unless told to. What an app writes holds
only what was changed, so that a better default reaches everybody who never touched it.

## Many queries

The terminal tools take several plans or queries and compare two runs of them. What is
worst, what counts as fixed and what the file looks like are the engine's to say.

**Order.** Worst finding, then pages, then time; what failed comes last. Pages are
those touched, cached or not, and temporary ones. They hardly change from run to run,
which times do.

**Comparison.** Queries match by name. A finding is the same one if it has the same
rule and table, or kind of node where there is no table: its figures change with every
run. A `hotspot` is left out throughout, as every plan has one.

**The file.** `--json` writes this, and `--baseline` and plan arguments read it:

```json
{
  "loblolly": 1,
  "queries": [{
    "name": "GetOrder", "query": "SELECT …", "error": null, "severity": "low",
    "planningMs": 0.18, "executionMs": 0.74, "pages": 44, "pagesRead": 0, "rows": 1,
    "calls": 1,
    "findings": [{
      "rule": "growingScan", "severity": "low", "title": "…", "detail": "…",
      "recommendation": "…", "index": "CREATE INDEX ON tenants (name);",
      "nodeId": 0, "node": "Seq Scan", "table": "tenants",
      "numbers": { "share": 1, "selfMs": 0.73, "pages": 44, "planRows": 1 }
    }],
    "nested": []
  }]
}
```

`loblolly` is the format's version, and goes up when a reader would have to change.
Severities are `note`, `low`, `moderate`, `high` and `critical`. A figure that is not
known is `null`, or left out of `numbers`. `nested` holds statements that functions
ran, in the same form, their figures added up over `calls` runs. With a baseline there
is a `comparison` too, with `queries` (`pages`, `executionMs`, `fixed`, `added`),
`onlyBefore` and `onlyAfter`. Numbers have at most four decimals, and control
characters are escaped, since a terminal may be reading.

**Parameters.** A query with `$1` is run as `PREPARE` and `EXPLAIN EXECUTE`, with
`plan_cache_mode = force_custom_plan` so that the plan is the one for these values.
Preparing it warms the catalog caches, so its planning time is that of a statement the
session has seen before, and lower than a first run's.

**Inside functions.** `EXPLAIN` does not look into a function. `auto_explain` does, and
sends its plans as notices when `log_nested_statements` is on. It reports the
statement being explained as well, whose text starts with `EXPLAIN (`: skip that one.
It takes a superuser to load and slows the run, so it is only done when asked for.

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

Two consequences a port meets as soon as it goes past the plan itself:

**Showing the statement's rows costs a second execution.** `EXPLAIN ANALYZE`
runs the query and discards its output; the plan is all it hands back, and
there is no way to get both from one execution. So collecting rows means
running the statement again — which should be opt-in, should never happen for a
statement that writes (a second `INSERT` can fail on a constraint the first one
satisfied), and must happen *after* the measured run, or it warms the cache and
flatters the timings it was supposed to leave alone.

**A console is not the analyzer and should not behave like one.** Always
rolling back is right for a tool you point at production; a console that
quietly undid your `INSERT` would be worse than one that runs it, because you
would believe it had worked. Offer a choice about *when* a write becomes
permanent instead, and default to requiring a commit. Two details are easy to
get wrong: reads should not open a transaction at all — holding one for a
`SELECT` pins a snapshot and sits idle-in-transaction for as long as somebody
reads, and a read has nothing to undo — and the state machine has to notice
transactions the user started themselves, including the three statements that
*look* like the end of one and are not: `ROLLBACK TO SAVEPOINT` rewinds within
a transaction, and `COMMIT PREPARED` / `ROLLBACK PREPARED` finish someone
else's.

Do not rely on that inference alone, because being wrong commits a write the
person believed they could undo. The server knows; ask it after any failure in a
transaction and before any write that depends on one. A failed `COMMIT` ends the
transaction where a failed `SELECT` aborts it. And a transaction dies with its
connection, so never reconnect silently: say that it is gone, and do not run the
statement that was meant for it.

## Reading result cells

Worth checking before trusting a grid, whatever driver a port uses. Most
Postgres drivers request the **binary** wire format wherever a type supports
it, so reading a cell's raw bytes as text works for `EXPLAIN (FORMAT JSON)` —
`json` has no binary format — and produces mojibake for every `bigint` and
`numeric`. Decode each cell as its own type, without going through a type that
holds less: `numeric` exceeds every native number, and dates include `infinity`
and BC. For the many types not worth decoding, have the server cast to `text`,
and never show undecoded bytes.

A limit on rows shown is not a limit on rows sent. Read through a cursor, or the
server delivers the whole table to a grid that shows 500 of it.

Keep SQL `NULL` distinguishable from the empty string, too. They are different
values, and a grid that renders both as blank hides a distinction Postgres was
careful to make.
