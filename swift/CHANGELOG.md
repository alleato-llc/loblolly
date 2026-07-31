# Changelog — Swift implementation

## Unreleased

### Changed

- Split into an app target and a `LoblollyEngine` SwiftPM package. The engine
  holds the parser, plan model, diagnostic rules, metric and node vocabularies,
  layout and SQL lexer, and depends only on Foundation. `swift test` now runs
  the whole suite with no Xcode, no PostgresNIO and no window server, which is
  what proves the boundary is real rather than asserted.
- Engine types are `public` where the app consumes them; tests reach the rest
  through `@testable`.
- Shared assets moved to the repo root; the app bundles `../fixtures` and
  `../themes` as folder resources.
- `scripts/` moved to `swift/scripts/` — both checks are Swift-specific.
- Both checks rewritten from bash to Python (`check_layering.py`,
  `check_file_shape.py`), per the repo-wide no-shell-scripts rule. Same limits,
  same output; the file-shape check was already Python inside a heredoc and is
  now just a file. Verified against planted violations of all four layering
  rules and both shape axes, not only against a clean tree.

### Fixed

- The inspector's raw-field dump filtered `node.raw` against
  `MetricGuide.keysShownElsewhere` and sorted the result in the view — deciding
  which of Postgres's fields matter, which is analysis. Moved to
  `MetricGuide.unmodelledFields(of:)`. Likewise the summary's settings list,
  now `ExplainDocument.sortedSettings`. Both are covered by tests that were
  impossible to write while the logic sat in a view: the raw dump and the
  modelled metrics must partition a node's keys, with no key shown twice and
  none dropped.
- The layering check missed both, because its filter/sort rule required a
  domain noun on the same line and neither had one — `extras` is a local name,
  and the chain's receiver was a line above. It now flags `.filter`/`.sorted`
  regardless of receiver, and recognises trailing-closure spelling
  (`findings.filter { … }`), which is the idiomatic form and was invisible to
  it. Also widened to `min`/`max`/`first`/`prefix`/`reduce` and friends on a
  domain collection.

### Added

- `salpa.yaml` describing the release lifecycle. Only the test stage is
  verified; see the file.
