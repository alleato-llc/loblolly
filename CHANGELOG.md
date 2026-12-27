# Changelog

Cross-cutting changes: the shared assets (`docker/`, `fixtures/`, `themes/`),
repo layout, and decisions affecting every implementation. Implementation
changes live in that implementation's changelog, e.g. `swift/CHANGELOG.md`.

## Unreleased

### Added

- Seven captured plans in `fixtures/plans/`: a CTE, a scalar InitPlan, a
  sequential scan re-run per row, nodes that never executed, a `BitmapAnd`, a
  filter across partitions, and a nested loop under a `Gather`. Each is a shape
  the Swift implementation got wrong and a port could too.
- `site/` — the landing page, modelled on the sibling `soroban` project's:
  the same layout, theme-before-paint handling and feature-card pattern, with
  the palette taken verbatim from `themes/loblolly-*.json` so the site is the
  app's design rather than something resembling it. Static HTML rather than
  Astro: soroban's site generates a spec page, two test reports and a benchmark
  page, and this one is a single page.
- Screenshot frames are placeholders naming the file they want. A missing shot
  reads as missing rather than as a drawing of an app that does not look like
  that; `site/README.md` says what to capture and where to put it.
- `docs/` — the cross-implementation reference. `ARCHITECTURE.md` records the
  engine/host boundary, the `EXPLAIN` semantics a port has to get right
  (exclusive time, shares of total work, the two meanings of `Actual Loops`,
  how far a `LIMIT` reaches) and the diagnostics catalogue; `PALETTE.md` records
  the palette format and the derivation rules, including the two that exist
  because specific shipped palettes broke naive versions of them.

### Changed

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
