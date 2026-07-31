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

### Added

- `salpa.yaml` describing the release lifecycle. Only the test stage is
  verified; see the file.
