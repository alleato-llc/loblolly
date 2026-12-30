# Loblolly — Swift implementation

A native macOS app for reading Postgres `EXPLAIN` and `EXPLAIN ANALYZE` output.

It connects to a database, runs the query, and turns the plan into a graph where
severity and cost are encoded as physical depth — plus a written explanation of
what happened, and a two-way link between the plan and the SQL that produced it.

```
┌──────────────┬─────────────────────────┬──────────────────┐
│  SQL editor  │      plan graph         │    analysis      │
│              │                         │                  │
│  click a     │  root at top, scans at  │  Summary  (prose)│
│  table name  │  the bottom, data       │  Findings (rules)│
│  to select   │  flowing upward         │  Node     (raw)  │
├──────────────┤                         │                  │
│  breakdown   │                         │                  │
│  bar / node  │                         │                  │
├──────────────┴─────────────────────────┴──────────────────┤
│  output: returned rows · plan JSON · psql console         │
└───────────────────────────────────────────────────────────┘
```

Every panel has a collapse button and a maximise button. Maximising is a
*swap*: the panel trades places with whatever is in the middle, so nothing
leaves the screen and pressing it again puts both back. The one panel that
cannot be collapsed is whichever is currently in the middle — that would leave
the window's largest area showing a title bar and nothing else.

## The name

*Loblolly* began as British nautical slang for a thick gruel — *lob*, to bubble;
*lolly*, broth — and drifted into meaning a mudhole, a boggy low spot. The pine
took the name because it colonises exactly that ground: wet bottomland nobody
else wants. Which is a fair description of an `EXPLAIN` plan before you have
tooling for it. It's a mire; this is the thing that thrives in it.

The shape fits too. A query plan is a tree that executes at the leaves and flows
up to a single root that returns your rows, and a loblolly has one unambiguous
trunk with the crown on top. The plan tree and the pine are the same drawing —
which is where the visual identity comes from, if it ever needs one.

Shortens to `lob` if this grows a command line.

## Getting started

```bash
# 1. Start the test database (seeds ~3.5M rows, takes about a minute)
cd ../docker && docker compose up -d

# 2. Generate the Xcode project and build
cd ../swift && xcodegen generate
xcodebuild -project Loblolly.xcodeproj -scheme Loblolly -configuration Debug build

# 3. Run it
open ~/Library/Developer/Xcode/DerivedData/Loblolly-*/Build/Products/Debug/Loblolly.app
```

The app defaults to the bundled container (`localhost:55432/loblolly`) and
picks up its password automatically, so pressing **⌘↩** should produce a plan
immediately. Any other host keeps its password in the Keychain.

Requires Xcode 26 / Swift 6, [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`), and Docker for the test database.

## What it does

**Visual depth conveys severity.** Two quantities are encoded independently so
they cannot be confused:

| Encoding | Meaning |
|---|---|
| Heat stripe (blue → red) | share of the plan's work this node did |
| Glow and border colour | a finding is attached to this node |
| Card elevation / shadow | combination of both — expensive *or* broken nodes float |
| Edge thickness (log scale) | rows that flowed along that edge |
| Blur and desaturation | node is off the selected data path |

A node can be expensive and perfectly fine (a large scan that has to happen), or
cheap and badly broken (a 500× row misestimate that wrecks every join above it).
Encoding cost and correctness separately keeps those cases distinguishable.

Selecting a node turns the canvas into a depth-of-field image: the selected
node, its ancestors and its whole subtree stay sharp; everything else recedes.

**Themes.** Settings ▸ Theme offers Light / Dark / System, with the palette for
each appearance chosen separately — so System swaps between *your* two picks
rather than one fixed pair. Changes apply immediately, and a miniature of the
whole window sits in Settings for when it covers the real one.

Ten palettes ship: the eight from the sibling Rust project (`rime`) — Dracula,
Nord, Gruvbox Dark, Solarized Dark, Solarized Light, GitHub Light, Neon Nights,
Phosphor — plus Loblolly Dark and Loblolly Light. The last two exist because
only two of the eight are light, so without them choosing Light mode offers
nothing tuned for this app.

A palette is the same nine semantic roles rime uses — `bg surface ink muted
hairline accent success warn danger` — and everything else is **derived**:

| Derived | From |
|---|---|
| severity ramp | `success` → `warn` → `warn`/`danger` blend → `danger` |
| heat ramp | `muted` → `success` → `warn` → `danger` |
| panel / card / vignette | `surface` and `bg`, blended |
| SQL syntax | `accent` (keyword), `warn` (string), `success`+`warn` (number) |

The greys are derived by **contrast target**, not by blend fraction, and that
distinction is the whole ballgame. A fraction is a distance in colour space, so
the same one lands on a different contrast ratio in every palette: the step
that read as pleasantly quiet on GitHub Light put Solarized Light's tertiary
text at 1.56:1, which is not faint but invisible. Each grey now walks from the
primary text colour toward the panel and stops when WCAG contrast reaches its
target, so every palette lands in the same place. `textPrimary` gains a 5.5:1
floor — a no-op on eight palettes, and the fix for both Solarized variants,
whose `ink` is below the body-text minimum against their own panel before
anything is derived from it.

One derivation exists because of a single palette, and a test pins it:
**Phosphor** defines `accent` and `success` as the same green, so numbers are
shifted toward `warn` or keywords and numbers would render identically. Tests
also check text drawn *over* a heat bar, since a tint spends contrast the panel
would otherwise provide.

Custom themes: drop a JSON file into
`~/Library/Application Support/Loblolly/Themes/` and relaunch. The file's own
`isDark` decides which picker it joins. Format matches the bundled files in
`../themes/`, and the `HexColor` encoding is shared with the sibling `soroban`
project — see [`docs/PALETTE.md`](../docs/PALETTE.md).

**The breakdown pane ranks every node.** Under the SQL editor, one bar per plan
node showing its share of the query's work — the row itself is the bar, filled
with the same heat colour the canvas uses. Default is plan order with
indentation, so the tree's shape is visible; a toggle switches to slowest-first
when you just want the worst offender on top.

Bars scale against the *heaviest* node rather than 100%: the top node is
typically around a third of the plan, so true-scale bars would all be stubs. The
printed percentage carries the honest figure. Nodes under 1% are dimmed rather
than hidden — in the recursive sample that is half of them, but removing rows
would break the tree the indentation exists to show.

Clicking a bar selects that node on the canvas; hovering one lifts its card. The
divider between the two is draggable and the pane collapses to its header.

The `%` and time columns are always in view. When a row is short of room its name
gives way instead: first the schema (`shop.order_items` becomes `order_items`),
then the end of the name. Hovering shows it in full, and indentation tightens on
very deep plans.

**The output panel** across the bottom has three tabs. **Plan JSON** is exactly
what the server sent; everything the app says is an interpretation of that
document, and having it a click away is what makes the interpretation
checkable. It is a foldable outline rather than a wall of text — a plan is deep
and has a few interesting keys per level, so collapsing the subtree you have
finished with *is* the navigation. Any branch copies out as JSON, and a Text
toggle gives the flat document back for select-all and search.

**Results** is what the statement returned, as a table that fills the panel:
draggable column dividers, adjustable row height, row selection, and ⌘C or a
context menu to copy a row, the page, the selection or everything as
tab-separated text. It **pages** rather than cutting off — page size and fetch
cap are separate settings, because they mean different things: page size is how
much is on screen, the cap is the real boundary.

Those rows are not free, and the panel is honest about why. `EXPLAIN ANALYZE`
executes the statement and throws its output away — the plan is all it hands
back — so the only way to show rows is to run the statement a second time.
That is opt-in in **Settings ▸ Running**, roughly doubles what an analysis
costs, and never happens for a statement that writes, where a second run could
fail on a constraint the first one satisfied. The plan is measured *before* the
extra run, so collecting rows cannot warm the cache and flatter the timings.
Reading stops at the fetch cap — the rows are collected in one pass inside the
rolled-back transaction, so there is nothing left to ask for more from
afterwards. NULL is drawn differently from an empty string, because they are
different values.

**Terminal** is a psql-style console against the same connection: `\dt`,
`\di`, `\d name`, `\l`, `\dn`, `\conninfo`, `\x`, `\timing`, `\?`,
history on the arrow keys, and any SQL you type. Each backslash command expands
to an ordinary catalogue query rather than a special code path, so it is
inspectable, its result is a result set like any other, and adding one is a
matter of writing SQL. It holds one long-lived connection — `SET`, `BEGIN` and
temp tables mean nothing if the next statement lands on a different backend —
and it is the one place in the app that does not roll back for you. See
[Safety](#safety) for what it does instead.

**Explain and Explain Analyze can be separate buttons.** By default one button
runs whatever the options menu says, ANALYZE included. **Settings ▸ Running**
splits that into **Explain** (⌘↩) and **Explain Analyze** (⇧⌘↩), which puts the
distinction on the screen instead of inside a menu — and removes ANALYZE from
the options menu, since the button now decides it. Both are always in the Plan
menu regardless.

**Every section of the inspector collapses.** Click any section title and it
folds away — and stays folded as you move between nodes, because "I don't care
about buffer counts" is a standing preference, not a comment on one node. The
long reference dumps (`All reported fields`, `Non-default settings`) start
closed; everything else starts open. **Settings ▸ Inspector** has a Reset if a
pane ends up folded into nothing.

**Every number is labelled and explained.** Metrics are grouped by the phase of
query processing they come from — what the planner *predicted*, what the
executor *measured*, and whether the prediction was right — and each row carries
a tooltip that opens with the raw EXPLAIN key (so you can still search the docs)
followed by a plain-language explanation.

Crucially the explanations depend on the **node**, not just the metric, because
EXPLAIN reuses one vocabulary for genuinely different things:

- `Actual Loops: 3` under a `Gather` means three *processes* ran the node once
  each, and the row counts are per-process averages. The same `3` under a
  `Recursive Union` means the node genuinely ran three times. The tooltip says
  which, and actively corrects the wrong reading.
- Self time on a `Sort` is real comparison work; on a `Limit` it is plumbing
  overhead that can only ever be near zero. Metrics that are *structurally*
  meaningless for a node type render dimmed with the reason, rather than looking
  as important as everything else.
- Estimated cost is in planner units, not milliseconds, and is only meaningful
  relative to sibling nodes.

All of this lives in `Analysis/MetricGuide.swift`, so the inspector, the node
cards and the summary tiles can never explain the same number two different ways.

**Node types are explained, not just named.** Every node kind gets three beats —
what it does, why the planner chose it, and what would make it a problem:

> **Parallel Seq Scan.** Reads every row in the table, start to finish, and
> throws away the ones that do not match. Several worker processes run this at
> the same time, each handling part of the data.
>
> *Why this was chosen:* there was no usable index, or Postgres expected to need
> a large fraction of the rows anyway.
>
> *Watch for:* a selective filter. If most of what it reads is immediately
> discarded, an index would let Postgres skip those rows. And because workers run
> concurrently, the row counts shown here are per-worker averages, not totals.

It appears in three places, all reading from `Analysis/NodeGuide.swift`:

- the **Node tab**, behind a "?" beside the node title — a popover, so opening
  it never shifts the metrics below. **Settings ▸ Inspector** switches this to
  an inline section instead, for anyone who would rather have the explanation
  on the page than a click away; the "?" disappears when it does
- the **card tooltip** on the canvas
- **Help ▸ Node Type Glossary** (⇧⌘/), a searchable list of every node type,
  usable with no plan loaded — search covers the descriptions too, so
  "spilled to disk" finds `Sort` and `Hash Join` without knowing either name

A short **introduction** runs on first launch. It is skippable from every step,
never reappears once dismissed, and can be replayed from **Help ▸ Show
Introduction Again** or from Settings.

**Textual summary.** The Summary tab explains the plan in prose — how long it
took, what shape it is, where the time actually went, whether the planner was
working from good information, what spilled to disk, and the highest-value
changes to make. The Findings tab lists every rule that fired, ranked worst
first, each with what was measured and what to do about it.

Nineteen rules exist, ranked `info` through `critical`; the catalogue with its
thresholds lives in [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md) rather
than here, because a second implementation has to match it. They stay quiet on
small numbers by design — a healthy plan should produce an empty list, not a
wall of technically-true trivia.

**Query linking.** Selecting a plan node lights up its whole footprint in the
SQL, at three strengths of the same colour:

| Strength | What it marks | From |
|---|---|---|
| Strong, bold, underlined | the table or alias the node reads | `Relation Name` / `Alias` |
| Medium | columns and literals it tests | `Hash Cond`, `Filter`, `Sort Key`, `Group Key`, … |
| Faint | columns it emits | `Output` |

So selecting a `Sort` tints the expression it sorts on; selecting a filtered scan
tints its predicate columns and the literal it compares against.

One hue at three intensities, rather than three hues, keeps this readable
alongside the syntax colouring and the severity ramp — it reads as a single
spotlight rather than a third colour system.

Matching works at the level of *atoms* (qualified column references and string
literals) because EXPLAIN reports Postgres's own rendering of an expression, not
your text: casts are added, expressions reparenthesised, literals normalised. In
practice aliases come back verbatim, so on the bundled sample 11 of 12 atoms
match. The twelfth is a date literal Postgres widened to a full timestamp — it
simply does not highlight, which is better than guessing.

Moving the caret onto a table name selects the node that read it. Reverse
lookup is deliberately limited to table names: columns are shared by many nodes,
so hit-testing them would make clicking around the query select nodes
unpredictably. Aliases take priority over table names, so a self-join resolves
to the right node. Editing the query marks the links stale rather than silently
misreporting.

## Safety

`EXPLAIN ANALYZE` genuinely executes its statement. Every run is therefore
wrapped in a transaction that is **always rolled back**, which makes it safe to
analyze an `UPDATE` or `DELETE` — you get the plan and the real timings, and the
rows are restored. The Summary tab says so explicitly after each run, and the
query pane warns before you run anything that writes.

A `statement_timeout` (default 60s) is applied so a runaway query cannot wedge
the app.

**The console is the deliberate exception.** A console that quietly undid your
`INSERT` would be worse than one that runs it — you would believe it had
worked. So it does not roll back for you; it offers a choice about *when* a
write becomes permanent. By default a write opens a transaction and waits, the
prompt becomes `db=*#`, and nothing is permanent until you press Commit.
Auto-commit is one switch away and says so while it is on. Reads never open a
transaction in either mode: holding one for a `SELECT` would pin a snapshot and
sit idle in transaction for as long as you read, and a read has nothing to undo.

Collecting result rows also runs the statement a second time, which is why it
is off by default, and why it never happens for a statement that writes — a
second `INSERT` can fail on a constraint the first one satisfied, turning a good
analysis into an error.

## In the terminal

`loblolly` prints a plan in a form meant to be read, and `loblolly --tui`
explores one. Same engine as the app, so the same findings and figures.

```bash
cd Terminal && swift build -c release      # .build/release/loblolly

loblolly plan.json                         # a saved plan
psql -XAt -c "EXPLAIN (ANALYZE, FORMAT JSON) SELECT ..." | loblolly
loblolly -d postgres://user@host/db -c "SELECT ..."
loblolly --test-db -f query.sql --tui      # the database in docker/
```

The rules can be turned off and their limits moved in `~/.config/loblolly/rules.json`,
for example `{"off": ["jitOverhead"], "heapFetches": {"minFetches": 5000}}`.
`--rules PATH` takes another file and `--default-rules` ignores yours. The limits are
listed in [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md#settings).

The app has the same settings under Settings → Rules, in the same file. It is sandboxed,
so it has an entitlement for that one folder: a
`temporary-exception.files.home-relative-path`, which App Store review often refuses.
If `~/.config` is a link to somewhere else, the sandbox may not let the app follow it.

`--only plan,stages` prints some sections, `--estimate` plans without running,
and `--help` has the rest. Connections come from options, a URL, or the usual
`PGHOST`, `PGPASSWORD` and so on, with `~/.pgpass` for the password. A host that
starts with a slash is the directory of a Unix socket.

### Many queries, and CI

```bash
loblolly -d mydb -f queries/ --params values.json       # a summary, the worst first
loblolly -d mydb -f queries/ --params values.json --json > before.json
loblolly -d mydb -f queries/ --params values.json --baseline before.json --fail-on moderate
loblolly -d mydb --foreign-keys                         # foreign keys with no index
```

`-f` takes files, several of them, or directories, with any number of statements in
each. In files written for sqlc the queries go by their names, and `@name`,
`sqlc.arg(name)` and the like work. Values are given with `--param 1=42` and
`--param status=open`, or in a file: `{"tenant": 7, "GetOrder": {"1": 42}}`.

`--role api --set app.tenant=7` runs a query as an application with row-level security
would, and `--nested` reports on the statements inside functions, for which the user
who connects has to be a superuser.

It ends with 0, or 1 if something failed, 2 for a mistake in the command line, and 3 if
`--fail-on` found something. The JSON is described in
[`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md#many-queries).

These are the terminal tool's only. The app has the role and the session settings, in
its connection's settings, and shows the suggested indexes. Its sandbox keeps it from
`~/.pgpass` and, most likely, from Unix sockets.

The explorer has four views:

- **Nodes**: the plan tree with each node's share of the work, its metrics, and
  the part of the query it answers for.
- **Stages**: the plan cut where one step has to finish before the next can
  start. This is what the tree does not show: which hash table was built first,
  and what the sort was waiting for.
- **Pipeline**: parse, analyse, rewrite, plan, execute, with the time for each.
  The first three come from the server's `log_parser_stats`, which needs a
  superuser or a grant, so they are missing for everyone else and for saved
  plans. They are measured on a second connection.
- **Findings**: what the diagnostics found. Enter goes to the node.

It is built on the sibling [`tint`](https://github.com/alleato-llc/tint), expected
beside this repository. Only `Terminal/` needs it. Its colours are the built-in
Loblolly Dark, or Light with `--light`; other themes are not loaded. Wide
characters, such as Chinese text in a query, will throw off the columns.

## The test database

`docker/` builds a deliberately imperfect e-commerce schema — the flaws are
load-bearing, so don't "fix" them:

- `order_items` (1.2M rows) has **no index on `product_id`**, forcing hash joins
- `orders.status` has `STATISTICS 1` and is heavily skewed, so estimates are wrong
- `reviews` (250k rows) is **never `ANALYZE`d** — the planner works from default
  selectivity and misses by ~60×
- `work_mem` is 4MB, so realistic sorts spill (`external merge`, ~12MB of temp files)
- `events` is partitioned across 20 monthly partitions with no index on `customer_id`

Eight curated queries ship in `../fixtures/queries.json`, each targeting a
specific pathology; load them from the **Samples** menu in the query pane.
Loading one clears the plan on screen, after offering to save it — a plan
sitting next to a query it did not come from invites every figure in the
inspector being read against the wrong text.

## Development

```bash
cd Engine && swift test          # the analysis suite, well under a second
cd ../Terminal && swift test     # the terminal tool; needs ../../../tint
cd .. && xcodebuild -project Loblolly.xcodeproj -scheme Loblolly build
./scripts/check_layering.py
./scripts/check_file_shape.py
```

The tests run against plan JSON captured from the real container rather than
hand-written fixtures, so the parser is exercised against exactly what Postgres
17 emits.

`Terminal/` has its own tests, which press keys and read the screen that results.
`Postgres/` has none: it is checked by running it against the container.

That speed comes from the split: `Engine/` is a plain SwiftPM package with no
dependencies at all, so `swift test` needs no Xcode, no PostgresNIO and no
window server. If anything in the analysis ever smuggled in a SwiftUI import,
that command is where it would surface. The app target has no tests of its own
by design — everything testable lives in the engine.

**The Xcode project is generated.** Edit `project.yml` and run
`xcodegen generate`; `Loblolly.xcodeproj` is gitignored and must never be
edited directly. New source files need a regenerate before they compile.

### No business logic in the front end

`App/Sources/Views/` renders; it does not decide. Domain thresholds, EXPLAIN key names,
filtering and sorting of plan data, and any parsing of server output belong in
`Model`/`Analysis`/`Layout`/`Query`. A view asks for a verdict — a `Severity?`,
a formatted string, an ordered list — never for the inputs to one.

This is a rule rather than a preference because it has bitten twice: the
estimate threshold was duplicated across the diagnostics engine, the metric
guide, the summary and the node card, and the canvas ended up showing a red
`180×` badge for an error the analysis had deliberately suppressed. It is also
what keeps logic testable — anything in `App/Sources/Views/` is unreachable from the test
target.

`scripts/check_layering.py` scans for the mechanical cases and fails on a match.
It found two genuine violations the first time it ran.

### One file, one responsibility

`scripts/check_file_shape.py` enforces two limits: **no file over 500 lines**,
and **no more than 2 primary types once a file passes 300 lines**. Extensions do
not count, so decomposing one entity across several is fine.

The type limit is the one that earns its keep. Both of the worst offenders here
were comfortably under 500 lines: `SQLInspector` (statement classification)
living inside the query linker, and `PasswordStore` (a Keychain wrapper) inside
connection settings. Neither would have been caught by a size rule.

Full rules in [CLAUDE.md](CLAUDE.md).

Environment hooks, for demos and for checking things the UI cannot be driven to
show. They exist because a GUI app has nowhere useful to print to, and the
database path is exactly where a bug hides in plain sight — the binary-format
decoding bug was found this way, not by reading the code.

| Variable | Effect |
|---|---|
| `LOBLOLLY_DEMO_PLAN=<name>` | load a bundled plan from `fixtures/plans/` — no database needed |
| `LOBLOLLY_AUTORUN=1` | run the current query on launch, with ANALYZE |
| `LOBLOLLY_CONSOLE=<command>` | run one console command on launch |
| `LOBLOLLY_DUMP_RESULTS=<path>` | write what came back to a file |
| `LOBLOLLY_SELECT=<id>` | select a node on launch |

The app is sandboxed, so a dump path has to be inside its container —
`~/Library/Containers/dev.loblolly.Loblolly/Data/tmp/…`. Pass them with
`open --env`:

```bash
open --env 'LOBLOLLY_CONSOLE=\dt shop.' \
     --env "LOBLOLLY_DUMP_RESULTS=$HOME/Library/Containers/dev.loblolly.Loblolly/Data/tmp/out.tsv" \
     Loblolly.app
```

### Layout

```
swift/
  Engine/                       a SwiftPM package, Foundation only
    Sources/LoblollyEngine/
      Model/      JSON decoding, plan tree, per-node metrics, formatting,
                  palettes and their derived roles, plan archiving,
                  the JSON outline, binary cell decoding
      Analysis/   diagnostic rules, metric and node vocabularies,
                  prose summary, breakdown rows
      Layout/     tidy-tree geometry
      Query/      SQL lexer, plan↔query linking, statement and transaction
                  classification, console command parsing and transaction state
    Tests/LoblollyEngineTests/  fixtures resolved from the repo root

  Postgres/                     a SwiftPM package, PostgresNIO
    Sources/LoblollyPostgres/   connecting, EXPLAIN execution, pipeline timing,
                                the console session, cell decoding

  Terminal/                     a SwiftPM package, PostgresNIO and tint
    Sources/LoblollyTerminal/   arguments, text report, explorer state
      Views/                    the explorer's screens
    Sources/loblolly/           the executable

  App/Sources/
    App/          AppModel, panel layout, preferences, console state
    Database/     Keychain
    Design/       Theme (palette → SwiftUI), ThemeManager, depth model
    Views/        canvas, panes, NSTextView-backed SQL editor
      Canvas/     edges, legend, empty state
      Inspector/  the three analysis tabs and their sections
      Output/     results table, JSON outline, console
      Settings/   connection, running, theme, inspector

  scripts/        check_layering.py, check_file_shape.py
  project.yml     XcodeGen input; the .xcodeproj is generated and gitignored
  salpa.yaml      release lifecycle (test and lint stages are real)
  CLAUDE.md       implementation rules
```

The shared assets live at the repo root rather than here, because they are the
contract between implementations: `../fixtures/` (captured plan JSON and the
sample queries), `../themes/` (the ten palettes), `../docker/` (the test
database), `../docs/` (what a port would have to match). The app bundles
`../fixtures` and `../themes` as folder resources.

## Known limitations

- **Pasted plans must be JSON.** Text-format `EXPLAIN` output is not parsed; use
  `FORMAT JSON`. The app always requests JSON for plans it runs itself.
- **Parallel plans report work, not wall time.** Below a `Gather`, Postgres
  reports per-worker averages, so node contributions are summed across workers
  and total more than the clock. Shares are therefore expressed against the
  plan's total *work* — labelled as such wherever it appears.
- Node positions are recomputed on every plan; there is no manual arrangement.
- **No plan-to-plan comparison.** "Did my index help?" and "why did this
  regress?" are the questions a diff feature should answer, and the app cannot
  yet. It needs run history and node matching across two trees.
- The breakdown pane has no collapsible subtrees, so a very large plan is a long
  list. Fine at the ≤21 nodes these fixtures produce.
- **A `SELECT` that calls a function which writes counts as a read.** Nothing in
  the text says otherwise, so in Transaction mode the console does not open a
  transaction for it and its effects are permanent. Type `BEGIN` first.
- **The console is SQL, not a shell.** `\dt`, `\d` and friends are there, but
  there is no `psql` process and no shell commands: the app is sandboxed, and a
  sandboxed child cannot read your files or run Homebrew binaries. A real
  terminal would mean removing the App Sandbox, which is not a change to make
  quietly.
- **Result rows are paged over what was fetched, not over the table.** The rows
  are read in one pass inside the transaction that is then rolled back, so
  there is nothing left to ask for more from. The fetch cap is the real
  boundary and the pager says when it was hit; server-side paging would mean
  holding that transaction and its locks open for as long as somebody browses.
- **No release binaries.** There is no signing identity, so the only way in is
  building from source. `salpa.yaml` marks its build and publish stages
  `UNVERIFIED` for the same reason.
