# Changelog

Cross-cutting changes: the shared assets (`docker/`, `fixtures/`, `themes/`),
repo layout, and decisions affecting every implementation. Implementation
changes live in that implementation's changelog, e.g. `swift/CHANGELOG.md`.

## Unreleased

### Added

- The rule `growingScan`, for a scan that is fast because its table is still small, and
  the limit `minExecutionMs` for `planningDominates`, which spoke of queries that took
  microseconds. Its plans in `fixtures/rules/` are captured anew.
- Fewer false alarms from `rowMisestimate`: nothing on a query that rightly returned no
  rows, or below a join or an `EXISTS` that stops early; and no advice to `ANALYZE` for
  a function's rows.
- `docs/ARCHITECTURE.md`: the JSON report, how runs are ranked and compared, and
  suggested indexes. `scripts/parity.py` covers all of it.
- `scripts/dependency_age.py` and a CI job: no dependency younger than a week. The lock
  files had 37, and those have gone back a version or so.
- `swift/Terminal/Package.resolved` is committed.
- A workflow that builds the terminal tools for a tag, with checksums, into a draft
  release.

- `rust/`, a second implementation: the terminal tool and a window. See
  `rust/CHANGELOG.md`.
- `scripts/parity.py`: runs both implementations on the fixtures, on thousands of
  altered copies of them, and on the sample queries, and compares the reports.
- `fixtures/rules/`: for each rule, a plan captured with its problem
  and one captured after the remedy. Both implementations test that the rule fires
  on the first and not on the second, and `scripts/parity.py` compares their reports
  on all of them. Seven rules had only been tried on hand-written plans.
  `scripts/capture_rules.py` makes them.
- `docs/ARCHITECTURE.md`: how to cut a plan into stages, and where the times for
  parse, analyse and rewrite come from.
- `LICENSE`: MIT, as in the sibling projects.
- Seven captured plans in `fixtures/plans/`: a CTE, a scalar InitPlan, a
  sequential scan re-run per row, nodes that never executed, a `BitmapAnd`, a
  filter across partitions, and a nested loop under a `Gather`. Each is a shape
  the Swift implementation got wrong and a port could too.
- `site/` — the landing page, matching the sibling `dorado` and `katydid` sites:
  their palette, structure, class names and theme handling, built with Astro as
  they are. It began as plain HTML, since one page does not need a framework;
  sharing the siblings' tooling is worth more than avoiding the dependency.
  Unlike theirs it has no Preact, because nothing on it needs an island yet. The
  screenshots are real, one per theme, captured by
  `swift/scripts/screenshots.py`.
- `docs/` — the cross-implementation reference. `ARCHITECTURE.md` records the
  engine/host boundary, the `EXPLAIN` semantics a port has to get right
  (exclusive time, shares of total work, the two meanings of `Actual Loops`,
  how far a `LIMIT` reaches) and the diagnostics catalogue; `PALETTE.md` records
  the palette format and the derivation rules, including the two that exist
  because specific shipped palettes broke naive versions of them.

- **CI and a deployed landing page.** Every push tests both implementations and
  compares their reports; one that touches `site/` deploys to
  <https://loblolly.alleato.dev>.
- **The landing page shows every version**: the Mac app, the Rust window and the
  terminal tool, on one plan, and which has what. `site/scripts/captures.py` makes the
  new pictures from the real programs.
- **Settings for the rules.** `~/.config/loblolly/rules.json` turns a rule off or moves
  the point where it starts to fire. The command-line tools read it, `--rules` names
  another file and `--default-rules` goes without. A report made with other limits
  says so. The format is in `docs/ARCHITECTURE.md`; `scripts/parity.py` tries it with
  random settings. Both apps have a screen for it.

### Changed

- `hotspot`, `triggerOverhead` and `jitOverhead` say nothing about a run shorter than
  10 ms. A large share of nothing is nothing.
- Three rules, after trying all of them on a real server. `heapFetches` needs 1,000
  fetches and `tempFiles` 1 MB: they used to report a scan of one row, and 8 kB.
  `memoizeIneffective` advised analyzing the inner relation, which does nothing; it
  now names the outer side, where the cache's keys come from. `docs/ARCHITECTURE.md`
  has these, and why `nestedLoopBlowup` misses very fast lookups.
- `docs/ARCHITECTURE.md` corrected after an audit of the Swift implementation
  (`swift/AUDIT.md`). It listed `Materialize`, `WindowAgg` and `RecursiveUnion`
  as stopping a `LIMIT`; they stream. `lossyBitmap` and `filterDiscard` were
  described wrongly. New: where an InitPlan's time is counted, which figures are
  totals, how findings are ranked, asking the server for transaction state, and
  reading rows through a cursor.
- Committed scripts are Python, not shell. Recorded in `CLAUDE.md`.
- `docs/ARCHITECTURE.md` gained the traps that appear once a port goes past the
  plan itself: showing the statement's rows costs a second execution and must
  come *after* the measured run; a console should not roll back the way the
  analyzer does, and its transaction tracking has to survive the three
  statements that look like the end of one and are not; and result cells must
  be decoded per type, because drivers ask for the binary wire format wherever
  a type has one — correct for `EXPLAIN`'s `json`, mojibake for `bigint`.
- `CLAUDE.md`: a rule about verifying database work by running it. Both of the
  bugs above passed review and were caught against the container.
- `docs/ARCHITECTURE.md` records two more things a port has to get right: query
  links are offsets and expire with the text, and a saved plan carries its
  statement under `Query Text` (the `auto_explain` key).
- `docs/PALETTE.md` now specifies the text greys as **contrast targets** rather
  than blend fractions, and documents why: a fraction produces a different
  amount of contrast on every palette, which is what made Solarized Light
  unreadable. Also records the rule for text drawn over a tinted fill. A port
  that copies the old fractions inherits the bug.

- Restructured as a monorepo. Implementations live in a directory each
  (`swift/` today); `docker/`, `fixtures/` and `themes/` moved to the root
  because they are the contract between implementations rather than the
  property of one.
- `Samples/` became `fixtures/`, split into `fixtures/plans/` (captured plan
  JSON) and `fixtures/queries.json` (the curated sample queries). The two had
  different purposes and only shared a folder.
