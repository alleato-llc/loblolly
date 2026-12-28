# Loblolly (Swift) — implementation rules

## No business logic in the front end

`App/Sources/Views/` and `Terminal/Sources/LoblollyTerminal/Views/` render. They
do not decide.

A view may lay out, colour, animate, size and format for display. It must not
contain domain knowledge about Postgres or about plans. Concretely, the
following belong in `Model/`, `Analysis/`, `Layout/` or `Query/`, never in a
view:

| Not in a view | Where it goes | Existing example |
|---|---|---|
| EXPLAIN JSON key names (`"Actual Rows"`, `"Hash Cond"`) | `Model` accessors | `PlanNode.outputColumns`, `PlanNode.conditionKeys` |
| Thresholds that decide severity (`factor >= 100`) | `Analysis` | `ExplainDocument.estimateSeverity(for:)` |
| Where a rule starts to fire, which people can change | `Analysis` | `RuleSettings` |
| Filtering or sorting any collection | `Analysis` / `Model` | `NodeGuide.search(_:)`, `PlanBreakdown.rows(for:order:)`, `MetricGuide.unmodelledFields(of:)`, `ExplainDocument.sortedSettings` |
| Parsing server output | `Model` | `ServerInfo.shortVersion` |
| Colour derivation from a palette | `Model` | `Palette.textTertiary`, `Palette.heat(_:)` |
| Wording that explains a domain concept | `Analysis` | `MetricGuide`, `NodeGuide` |

**Views ask for a verdict, not for the inputs to one.** A card takes a
`Severity?` and colours by it; it does not receive a factor and compare it to
10. That is the difference between one source of truth and four copies drifting
apart.

### Why this is a rule and not a preference

The estimate threshold was duplicated across the diagnostics engine, the metric
guide, the summary and the node card. Twice that produced a user-visible bug:
the canvas showed a red `180×` badge for an error the analysis had deliberately
suppressed, because the card had its own copy of the rule. Centralising the
*logic* was not enough — the *numbers* stayed duplicated and it regressed again.

### The other reason: testability

`Engine/` is a SwiftPM package with no dependencies, so `swift test` runs the
whole analysis suite with no Xcode, no PostgresNIO and no window server, in
about a fifth of a second. **Anything in `App/` is unreachable from a test** —
the app target has none, by design. Logic put there is logic that cannot be
asserted on, which is the practical reason the rule above is a rule.

### Enforcement

`scripts/check_layering.py` scans both `Views/` for the patterns above and fails on a
match. Run it before committing; it is not a substitute for judgement, but it
catches the mechanical cases.

```bash
./scripts/check_layering.py
```

If a match is a genuine false positive, restructure rather than suppress — the
check is deliberately unable to be silenced inline.

Note that `.filter` and `.sorted` are flagged **whatever the receiver is
called**, including a bare `.sorted { … }` continuing a chain from the line
above. Choosing which elements appear, or in what order, is a decision; a view
renders the sequence it is handed. Ordering a dictionary counts — a dictionary
has no order, so somebody has to pick one, and that somebody is the model.

## One file, one responsibility

Two limits, checked by `scripts/check_file_shape.py`:

1. **No file over 500 lines.**
2. **No more than 2 primary types once a file is over 300 lines.**

A *primary type* is a top-level `struct`/`enum`/`class`/`actor`/`protocol`.
Extensions do not count — spreading one entity across extensions is fine, and
often the point.

The second limit is the one that earns its keep. Line count only finds files
that are *long*; type count finds files that have quietly taken on several
unrelated responsibilities, which is the actual problem. Both of the worst
cases in this codebase were comfortably under 500 lines:

- `SQLInspector` (is this statement a write?) living inside the query linker
- `PasswordStore`, a Keychain wrapper, living inside connection settings

Neither belongs where it was; neither would have been caught by a size rule.

**Satellite types are not a violation.** `NodeKind`, `BufferUsage` and
`NodeMetrics` exist only to compose `PlanNode` — that is one entity decomposed,
not four responsibilities. The rule permits two primary types precisely so a
type plus its closely-bound companion can share a file. When a split is
genuinely wrong, restructure rather than argue with the checker.

The check cannot see cohesion, only counts. It will miss a small file holding
two unrelated actors — judgement still applies.

## Other conventions

- **The Xcode project is generated.** Edit `project.yml`, then run
  `xcodegen generate`. Never edit `Loblolly.xcodeproj` — it is gitignored.
  New source files need a regenerate before they compile.
- **Fixtures are real output.** Everything in `../fixtures/plans/` was captured
  from the Docker container with the exact option string the app sends. Do not
  hand-write plan JSON for tests unless the case cannot occur in practice
  (a self-join, an unreachable node type).
- **The test database's flaws are load-bearing.** Missing indexes, the
  `STATISTICS 1` on `orders.status`, the never-analyzed `reviews` table and the
  4MB `work_mem` all exist to produce specific pathologies. Do not "fix" them.
- **Themes derive, they do not hardcode.** A palette carries nine semantic
  roles; every other colour is computed from them in
  `Engine/Sources/LoblollyEngine/Model/Palette.swift`, and tested against all
  ten shipped palettes. Never add a literal colour to a view — the awkward
  palettes (Phosphor's identical accent/success, Nord's low-contrast muted) are
  exactly what those tests catch. Derive by **contrast target**, not by blend
  fraction: a fraction lands on a different ratio in every palette, which is
  how Solarized Light's tertiary text once ended up at 1.56:1.
- **One vocabulary.** A node is named by `PlanNode.title` everywhere — card,
  inspector, findings, breakdown, glossary. A colour means one thing:
  `Theme.heat` is share of work, the severity ramp is how bad something is.
