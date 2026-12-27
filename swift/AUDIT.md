# Audit findings

A correctness audit of the Swift implementation, run on 2026-12-27 against
commit `5458462` and the Postgres 17 container in `docker/`.

**How it was checked.** The app's own database and console sources were compiled
unmodified into a throwaway harness and run against the container, comparing
what they said with `psql`. Findings marked *reading* were established from the
source only; the UI was not driven. All 196 engine tests passed beforehand, so
none of this was covered.

**Status**: `test` means a regression test in the engine suite covers it.
`container` means the original failure was replayed against the database and no
longer happens; the app target has no tests, so nothing guards those. `builds`
means the change compiles and was not exercised.

## Console

| ID | Finding | Status |
|---|---|---|
| C1 | After a `COMMIT` that fails (deferred constraint), the state sticks at "aborted" and the next write auto-commits | fixed: container |
| C2 | After the connection drops mid-transaction, the console silently reconnects and later writes auto-commit | fixed: container |
| C3 | Switching server mid-transaction carries "open" to the new server, where writes auto-commit | fixed: container |
| C4 | `SELECT … INTO t` is classified as a read, so it creates the table with no transaction | fixed: test, container |
| C5 | `COMMIT AND CHAIN`, `ROLLBACK WORK TO SAVEPOINT`, `PREPARE TRANSACTION` and recovery through a savepoint leave the wrong state showing | fixed: test, container |
| C6 | Changing only the username keeps the old user's session | fixed: container |
| C7 | `VACUUM` always fails in Transaction mode, though the app recommends it | fixed: test, container |
| C8 | `SHOW`, `SET` and plain `EXPLAIN` open a transaction | fixed: test, container |
| C9 | A `SELECT` returning no rows reports "OK" rather than an empty result | fixed: container |
| C10 | `\dt shop.*`, `\d name;` and `\di schema.table` find nothing; `_` acts as a wildcard | fixed: container |

## Reading data

| ID | Finding | Status |
|---|---|---|
| D1 | `jsonb`, arrays, `interval`, `time`, `inet`, `money`, `oid`, ranges and others are shown as raw binary | fixed: test, container |
| D2 | `numeric` `NaN`/`Infinity` show as `0`; large numerics lose digits; `1.50` shows as `1.5` | fixed: test, container |
| D3 | `infinity` timestamps show as the year 294277; fractional seconds are dropped; a `date` gains a time | fixed: test, container |
| D4 | The row cap does not stop the server sending: 500 of 1.2M rows took 11 s (debug build) | fixed: container |
| D5 | `pg_stat_statements` counts and timings are all read as 0 (no screen uses them yet) | fixed: container |
| D6 | Error positions are offset by the `EXPLAIN (…)` prefix the app adds | fixed: container |

## Plan model

| ID | Finding | Status |
|---|---|---|
| P1 | CTE and InitPlan time is counted twice: once in the subplan, again in the node that reads it | fixed: test, container |
| P2 | A number beyond the 64-bit range crashes the app | fixed: test |
| P3 | `Query Identifier` loses its last digits, including in saved plans | fixed: test, container |
| P4 | Nodes that never ran, and `BitmapAnd`/`BitmapOr` (which always report 0 rows), are judged as misestimates | fixed: test |
| P5 | `Materialize`, `WindowAgg` and `Recursive Union` are treated as blocking a `LIMIT`, but stream. Also wrong in `docs/ARCHITECTURE.md` | fixed: test |
| P6 | Turning COSTS or TIMING off does nothing, because Postgres defaults both on | fixed: container |
| P7 | Under a `LIMIT`, estimate-only cost shares give the child 100% | fixed: test |

## Diagnostics and ranking

| ID | Finding | Status |
|---|---|---|
| R1 | `sequentialScan`, `filterDiscard`, `joinFilterDiscard` use per-loop rows: a scan reading 1.8M rows over 200 loops got no finding | fixed: test, container |
| R2 | `sequentialScan` fires below the documented 90% discard | fixed: test |
| R3 | `heapFetches` divides a total by per-loop rows: 100% reported, about 2% true | fixed: test |
| R4 | `lossyBitmap` blames `work_mem` when the bitmap was exact | fixed: test |
| R5 | `tempFiles` repeats a spill `hashSpill` already reported, and counts read plus written as "wrote" | fixed: test, container |
| R6 | `ioBound` and "Time waiting on disk" include the children's I/O | fixed: test |
| R7 | `diskSort` suggests a `work_mem` that still spills: 16MB suggested, 32MB needed | fixed: container (7 sorts, all then in memory) |
| R8 | Findings rank by severity then plan position; "Highest-value changes" ignores value | fixed: test, container |
| R9 | A hotspot alone makes the verdict "serious inefficiencies", even for a 2.4 ms `count(*)` | fixed: test, container |
| R10 | Partitions flood the list: 28 findings on the event funnel, 25 of them Low | fixed: test, container |
| R11 | A large overestimate is High on the card and Moderate in the list | fixed: test |

## Explanations and UI

| ID | Finding | Status |
|---|---|---|
| U1 | Plain `EXPLAIN` says "0 of 2 workers started"; "a 3th of the work" | fixed: test |
| U2 | The inner side of a nested loop under a `Gather` claims "6723 parallel workers" | fixed: test |
| U3 | Semi, anti, right and full joins are described as left joins | fixed: test |
| U4 | A copied JSON branch does not escape quotes or newlines | fixed: test |
| U5 | Rounding boundaries: `1000k`, `1000 ms`, `1m 60s` | fixed: test |
| U6 | The View menu is defined twice (*reading*) | fixed: builds |
| U7 | "Restore …" in the View menu does nothing (*reading*) | fixed: builds |
| U8 | The SQL editor does not recolour when the theme changes (*reading*) | fixed: builds |
| U9 | `EXPLAIN SELECT …` in the editor is treated as a write, so rows are not collected | fixed: test, container |
| U10 | `E'it\'s'` strings are mis-tokenised | fixed: test |
| U11 | Partition scans are not linked to the query | fixed: test, container |
| U12 | A column named like a keyword (`o.key`) is coloured as one and not linked | fixed: test |

## Not fixed

- An unqualified name that is also a keyword (`SELECT key FROM t`) is still
  coloured as a keyword and not linked. Telling them apart takes a parser.
- A `SELECT` that calls a function which writes is treated as a read, so
  Transaction mode does not protect it. The text of the statement does not say.
- Types the app cannot decode are named rather than shown when they come back
  from `INSERT … RETURNING`. Those rows cannot be read through a cursor, so the
  server cannot be asked to convert them.
- With COSTS off and no ANALYZE there is nothing to show, and node cards print
  `0` for cost and rows.
- On Postgres 17 a parallel bitmap scan reports only the leader's lossy blocks,
  so `lossyBitmap` can miss one that went lossy in a worker.
