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

### Added

- `salpa.yaml` describing the release lifecycle. Only the test stage is
  verified; see the file.
