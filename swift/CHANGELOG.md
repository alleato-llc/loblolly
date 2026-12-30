# Changelog — Swift implementation

## Unreleased

### Changed

- The database code moved out of the app into a `LoblollyPostgres` package, which
  the terminal tool shares. Plain `EXPLAIN` now asks for `SUMMARY`, so an
  estimate reports its planning time.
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

- **Many queries at once.** `loblolly` takes several plans, SQL files, directories and
  sqlc's query files, and prints a summary with the worst first. `--json` for other
  programs, `--fail-on` for CI, `--baseline` to compare with an earlier run.
- **Queries as an application runs them**: `--param` and `--params` for `$1` and `@name`,
  `--role` and `--set` for row-level security, `--nested` for statements inside
  functions.
- Findings come with a `CREATE INDEX` where one would help, and `--foreign-keys` lists
  the foreign keys that have none.
- Unix sockets and `~/.pgpass`, in the terminal tool.
- The app shows the suggested indexes, and has a role and settings in its connection
  settings, which its console uses too.
- **A terminal tool.** `loblolly` prints a plan as a short report, and
  `loblolly --tui` explores one, from a file, standard input or a live query. In
  `Terminal/`, on the sibling `tint`. See the README.
- **Stages and pipeline**, in the engine: `ExplainDocument.stages` cuts a plan
  where one step has to finish before the next, and `QueryPipeline` times the
  steps from parse to execute. The app does not show either yet.
- Documentation brought level with the code. `README.md` had drifted furthest:
  its source tree still described the pre-monorepo layout, the test count and
  command predated the engine package, and the theme section still explained
  the blend-fraction derivation that contrast targets replaced. The output
  panel, the console, the panel chrome and the split run buttons are described;
  the diagnostics catalogue is linked rather than duplicated, since a port has
  to match it.

- **Every panel maximises and collapses.** Maximising is a swap: the panel
  trades places with whatever is in the middle, so nothing goes off screen and
  the gesture is its own inverse. Collapsing folds a panel to its title bar.
  The one panel that cannot collapse is whichever is currently in the middle —
  otherwise the window's largest area would be a title bar and nothing else.
  A View menu does the same from the keyboard, with Reset Layout.
- A **Terminal** tab: a psql-style console over the configured connection, with
  `\dt`, `\di`, `\d`, `\l`, `\dn`, `\conninfo`, `\x`, `\timing` and
  `\?`. Each backslash command expands to an ordinary catalogue query rather
  than a special code path, so it is inspectable and its result is a result set
  like any other. Up and Down walk the history.
- The console has a **transaction mode**, switchable in the panel and defaulted
  in Settings ▸ Running. The default is **Transaction**: a write opens one and
  waits, the prompt gains psql's `=*#`, the bar turns amber and counts what is
  uncommitted, and nothing is permanent until you press Commit. Auto-commit is
  the other option, and says so in the bar. Reads never open a transaction in
  either mode — holding one for a `SELECT` would pin a snapshot and sit idle in
  transaction for as long as somebody reads, and a read has nothing to undo.
  A failed statement is reported as an aborted transaction, which is what
  Postgres does to it, and only Roll Back is offered until it is cleared.
- The console holds **one long-lived connection**, unlike the analyzer's
  one-shot runs: `SET`, `BEGIN` and temp tables only mean anything if the next
  statement lands on the same backend. It is also the one place in the app that
  does **not** roll back — a console that quietly undid your `INSERT` would be
  worse than one that runs it — and the pane says so before you type.
- An **Output** panel across the bottom of the window, with two tabs: the rows
  the statement returned, and the plan JSON exactly as the server sent it. The
  analysis in the other panes is an interpretation of that JSON, and having the
  source beside it is what makes the interpretation checkable.
- The results tab is a real table filling the panel: draggable column dividers,
  an adjustable row height, click-to-select rows, ⌘C and a context menu that
  copies a row, the page, the selection or everything as tab-separated text
  (NULL copies as empty, not as the word, so a spreadsheet does not turn a
  missing value into a string).
- The grid **pages** rather than stopping at a limit. The fetch cap and the
  page size are separate settings and mean different things: the page size is
  how much is on screen, the cap is the real boundary. Paging happens over what
  was fetched because the rows are read in one pass inside a transaction that
  is then rolled back — server-side paging would mean holding that transaction
  and its locks open for as long as someone browses.
- The plan tab is a **foldable outline**: expand and collapse any node, expand
  or collapse a branch, copy a branch as JSON. A plan is a deep document with
  a few interesting keys per level, so folding is the navigation. A Text
  toggle keeps the flat document for select-all and search.
- Result rows are opt-in (**Settings ▸ Running**), because they cost a second
  execution: `EXPLAIN ANALYZE` runs the statement and discards its output, so
  the only way to show rows is to run it again. The plan is measured first, so
  the extra run cannot warm the cache and flatter the timings; statements that
  write are never re-run; reading stops at a configurable row limit.
- **Settings ▸ Running** can split the toolbar's single play button into
  separate **Explain** (⌘↩) and **Explain Analyze** (⇧⌘↩) buttons. With them
  split, ANALYZE leaves the options menu — the button decides it, and a
  checkbox that could disagree with the button is worse than no checkbox. Both
  commands are in the Plan menu either way, which they were not before: there
  was only one, and it ran whatever the options happened to say.
- Every section of the inspector collapses, in all three tabs, and the state
  persists across node selection — collapsing "Data access" is a statement
  about what someone cares about, not about the node they happened to have
  selected. `All reported fields` and `Non-default settings` keep starting
  closed; the summary's stat grid and prose gained headers so they collapse
  like the rest. Only explicit choices are stored, so a section added in a
  later version arrives at its own default rather than inheriting a stale one.
- **Settings ▸ Inspector**: node explanations can be shown as an inline
  collapsible section instead of a popover behind the "?". Choosing inline
  removes the "?" entirely, since nothing needs opening. Also a Reset for the
  collapsed sections, for a pane folded into nothing.
- Loading a sample clears the plan on screen, after offering to save it. The
  results describe the previous statement, and a plan sitting next to a query
  it did not come from invites every figure in the inspector being read against
  the wrong text.
- Saved plans are self-contained: `PlanArchive` writes the statement into the
  plan JSON under `Query Text`, the key `auto_explain` uses, so reopening one
  restores the query links. `auto_explain` output now also opens with its query
  already attached, where before it would have been linked against whatever was
  in the editor.

### Fixed

- **The breakdown pane cut off its time column** at the default window size.
  Rows were as wide as their longest name and the pane scrolled sideways, so on
  a deep plan the figures were out of view. Rows now fit the pane; a long name
  loses its schema, then its end, and shows in full on hover.
- **An audit against the live database**, recorded finding by finding in
  [AUDIT.md](AUDIT.md). What changed for anyone using the app:
  - **The console could commit writes it showed as uncommitted**: after a failed
    `COMMIT`, a dropped connection or a change of server, and for
    `SELECT … INTO`. It now asks the server for the transaction's state instead
    of inferring it, and never reconnects silently into a transaction.
  - `VACUUM` and `CREATE INDEX CONCURRENTLY` work in Transaction mode, and
    `SET`, `SHOW` and plain `EXPLAIN` no longer open a transaction.
  - Result cells of every type read as `psql` prints them. `jsonb`, arrays,
    intervals and addresses were raw bytes; large and special numerics, BC and
    infinite dates, and fractional seconds were wrong.
  - Rows are read through a cursor, so the row limit stops the server too.
  - CTE and subquery time is no longer counted twice, which had made cheap CTE
    scans look like the hotspot.
  - Rules compare total rows rather than per-loop averages, and no longer report
    nodes that never ran, exact bitmaps, or one spill twice.
  - The suggested `work_mem` allows for in-memory overhead.
  - Turning off COSTS or TIMING takes effect.
  - Smaller fixes to explanations, formatting, the View menu and query links.
- Findings of equal severity are ordered by share of work, "Highest-value
  changes" by share, and partitions are grouped. A hotspot alone no longer makes
  a plan "seriously inefficient".
- Result cells were decoded by reading their raw bytes as text, which is right
  for `EXPLAIN (FORMAT JSON)` — `json` has no binary wire format — and wrong for
  everything else. PostgresNIO requests binary wherever a type supports it, so
  a `bigint` arrived as eight bytes rendered as mojibake and every numeric
  column in the new results grid was garbage. Cells are now decoded as their
  own type. Found by running it against the container, not by reading it.
- Query result timing summed only the fractional part of the elapsed duration,
  which would have reported a 2.5s query as 500ms.
- Query highlighting used stale link ranges after the query changed. The ranges
  are character offsets into one exact string, so applied to an edited query
  they lit up half-tokens and empty spans — visible when switching samples with
  a plan on screen. `QueryLinkIndex` now carries the text it was built from and
  returns nothing for any other, so the guard cannot be forgotten at a call
  site rather than being one `if` in the app.

- Text was unreadable on low-contrast palettes, worst on Solarized Light, where
  tertiary text sat at 1.56:1 against its panel and the breakdown pane's
  subjects and durations were effectively invisible. The greys were derived as
  fixed blend fractions, which yields a different contrast on every palette:
  secondary ranged from 2.05:1 (Nord) to 7.98:1 (Loblolly Dark). They are now
  derived by walking toward the panel until a WCAG contrast target is met, so
  every palette lands at 3.8–4.0 secondary and 2.75–2.8 tertiary. `textPrimary`
  gains a floor of 5.5:1 — a no-op on eight palettes, and the fix for both
  Solarized variants, whose `ink` is 3.6:1 and 4.1:1 against their own panel.
- The palette check that should have caught this measured Rec. 601 luminance
  *gaps* against a threshold of 0.03, which invisible text passes. It now
  measures WCAG contrast ratios, asserts the greys stay ordered, and checks the
  composite of text over a heat bar across the whole ramp.
- Breakdown rows: the bar is now an opaque `Palette.heatFill` mixed by the
  model rather than an alpha applied in the view, capped at 20% because past
  that the tint eats its own labels. Subjects and durations moved from tertiary
  to secondary, since they sit on that fill. Worst case across all palettes is
  now 2.38:1 where it was 1.11:1.
- `Palette.swift` split: `HexColor` moved to its own file. It had grown a third
  primary type past 300 lines, which the file-shape check caught.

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
