# Changelog — Rust implementation

## Unreleased

### Added

- `loblolly`, the command-line report: a saved plan or a live query as a summary,
  pipeline times, plan tree, stages and findings. The report is identical to the
  Swift tool's.
- `loblolly --tui`, the explorer: nodes, stages, pipeline and findings, with the
  part of the query a node answers for marked. Built on `ratatui`. `--light` picks
  the light theme.
- In the engine, what the explorer needed: descriptions of each kind of node, the
  figures worth showing for one, a plan told in prose, links from nodes to the
  query's text, and palettes read from `themes/`.
- `loblolly-gui`, a window on `rime`: the query with the selected node's part of it
  marked, a breakdown of where the time goes, the plan as a graph, and what it
  means. Plans come from a database, a file or the clipboard. All ten shared
  themes. See `README.md` for what the Swift app has and this does not.
- In the engine, what the window needed: the graph's layout, saved plans that carry
  their query, the summary's headline figures, and what each metric means.
