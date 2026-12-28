# Loblolly (Rust) — implementation rules

- **Meaning lives in `loblolly-engine`.** A frontend may lay out, color and format.
  It does not hold thresholds, know EXPLAIN's key names or choose an order: it
  asks for a verdict (`estimate_severity`, `is_trivial`) and shows it. The reasons
  are in `../swift/CLAUDE.md`, which learned them the hard way.
- **The report matches the Swift one byte for byte.** Build both and run
  `../scripts/parity.py` after touching the engine or the report. It compares
  piped output, so not colors; and it seldom lands exactly on a limit, so a new
  threshold needs a case on each side of it in `loblolly-engine/tests/rules.rs`.
- **`parity.py` does not see the explorer or the window.** Nor the node
  descriptions, metrics and their explanations, prose, headline figures, graph
  layout and query links that only they show. A change to one of those has to be
  made in both implementations and compared by hand, with the same plan open in
  each.
- **The explorer's state draws nothing.** What a key does belongs in
  `tui/explorer.rs`, where a test can press it; the other files in `tui/` turn that
  state into lines. Text from a plan or a query goes through `text::clean` before
  it reaches the screen.
- **The window's state does no work.** `App::step` in `loblolly-gui` returns jobs as
  `Effect`s, and `main.rs` runs them, so that a test can play a whole session.
  Nothing secret goes in a `Message` or the preferences file.
- **A widget the window lacks goes in `rime`**, without knowing about plans.
- **`reduce`, not `max_by`, to pick a node.** Rust's `max_by` returns the last of
  equals and Swift's `max` the first.
- **Statements go through `prepare`.** `simple_query` and `batch_execute` accept
  several at once, and `SELECT 1; COMMIT; ...` would leave the transaction that
  makes ANALYZE safe. Those two are for text written here.
- **No `unsafe`**: the workspace forbids it.
- Unit tests go in a sibling file (`#[cfg(test)] mod tests;`), tests of a crate's
  public behavior in its `tests/`.

```bash
cargo fmt && cargo clippy --all-targets && cargo test
```

`loblolly-gui` is a workspace of its own, so run them in its directory too.
