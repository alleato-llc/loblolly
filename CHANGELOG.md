# Changelog

Cross-cutting changes: the shared assets (`docker/`, `fixtures/`, `themes/`),
repo layout, and decisions affecting every implementation. Implementation
changes live in that implementation's changelog, e.g. `swift/CHANGELOG.md`.

## Unreleased

### Added

- `docs/` — the cross-implementation reference. `ARCHITECTURE.md` records the
  engine/host boundary, the `EXPLAIN` semantics a port has to get right
  (exclusive time, shares of total work, the two meanings of `Actual Loops`,
  how far a `LIMIT` reaches) and the diagnostics catalogue; `PALETTE.md` records
  the palette format and the derivation rules, including the two that exist
  because specific shipped palettes broke naive versions of them.

### Changed

- Committed scripts are Python, not shell. Recorded in `CLAUDE.md`.

- Restructured as a monorepo. Implementations live in a directory each
  (`swift/` today); `docker/`, `fixtures/` and `themes/` moved to the root
  because they are the contract between implementations rather than the
  property of one.
- `Samples/` became `fixtures/`, split into `fixtures/plans/` (captured plan
  JSON) and `fixtures/queries.json` (the curated sample queries). The two had
  different purposes and only shared a folder.
