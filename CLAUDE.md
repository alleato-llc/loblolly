# Loblolly — repo-wide rules

Rules that apply everywhere. Implementation-specific rules live with the
implementation: see [`swift/CLAUDE.md`](swift/CLAUDE.md) and
[`rust/CLAUDE.md`](rust/CLAUDE.md).

## The shared assets are a contract

`docker/`, `fixtures/` and `themes/` sit at the repo root because they are what
makes two implementations comparable. Changing them affects every port.

- **`fixtures/plans/*.json`** is real `EXPLAIN (ANALYZE, BUFFERS, VERBOSE,
  SETTINGS, FORMAT JSON)` output captured from the container, not hand-written.
  Add a fixture by capturing one, not by editing JSON. The exceptions are the
  handful of rule tests whose condition cannot be forced locally — a stale
  visibility map, a trigger, a cold cache — and those say so at the point of
  use.
- **`fixtures/rules/*.json`** is a pair of captured plans for each rule, one with its
  problem and one after the remedy. `scripts/capture_rules.py` makes them, in a
  database of its own. A new rule needs a pair.
- **`themes/*.json`** is the palette format, shared with the sibling `soroban`
  project. Nine semantic roles plus `isDark`; everything else is derived by the
  implementation.
- **`docker/`** flaws are deliberate. See the README.
- **`docs/`** is what a port would have to match, not a description of the
  Swift app. Something belongs there when getting it wrong would make two
  implementations disagree about a plan; otherwise it belongs in the
  implementation's own README.

## The implementations have to agree

A change to what a plan *means* (a rule, a threshold, a figure, the wording of a
finding) lands in both `swift/` and `rust/`. Run `scripts/parity.py` after one:
it compares the two command-line reports byte for byte.

## Verify against the database, not against the code

The parts that touch Postgres are where reading the code proves least. Two real
bugs shipped past review and were caught by running the thing: result cells
decoded as raw text, which is correct for `EXPLAIN`'s `json` and mojibake for
every `bigint`, and an elapsed-time calculation that dropped whole seconds. The
app has launch hooks (`LOBLOLLY_CONSOLE`, `LOBLOLLY_DUMP_RESULTS`, …) for
exactly this; see `swift/README.md`. If a change touches the driver, run it
against the container before saying it works.

## Tooling scripts are Python

No shell scripts. Anything that would have been a `.sh` — checks, generators,
fixture capture — is a Python 3 file with no third-party dependencies, run
directly via its shebang. Shell is still fine for a one-off command in a doc or
a `salpa.yaml` stage; the rule is about committed scripts, which grow, acquire
error handling, and are worse in bash at every step past the first.

## Honesty

- Do not invent metrics, benchmarks or timings. If it cannot be measured here,
  leave it out.
- Be direct about limitations rather than working around them in prose.
- When a check or a test cannot verify something, say so rather than implying
  it passed.

## Changelog

Route by what was touched: a change confined to one implementation goes in that
implementation's `CHANGELOG.md`; anything affecting the shared assets, the docs,
or a cross-implementation decision goes in the root `CHANGELOG.md`. Record a
cross-cutting decision once and point at it, rather than duplicating the
reasoning into each implementation.

## Scope

- Keep changes to what was asked.
- Do not add dependencies without asking.
