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
└──────────────┴─────────────────────────┴──────────────────┘
```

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

Two of those derivations exist because of specific palettes, and tests pin them:
**Phosphor** defines `accent` and `success` as the same green, so numbers are
shifted toward `warn` or keywords and numbers would render identically;
**Nord**'s `muted` sits only 0.07 luminance above its `surface`, so tertiary
text is derived as a fraction of the distance back to the panel rather than a
fixed step toward the background, which would sink it into the panel.

Custom themes: drop a JSON file into
`~/Library/Application Support/Loblolly/Themes/` and relaunch. The file's own
`isDark` decides which picker it joins. Format matches the bundled files in
`Themes/`, and the `HexColor` encoding is shared with the sibling `soroban`
project.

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

Subjects are never truncated — a middle-elided `shop…items` is unreadable — so
rows grow to fit and the pane scrolls horizontally instead. Every row takes the
width of the widest one, which is what keeps the `%` and time columns aligned
and bars of equal share the same length.

**The output panel** across the bottom has two tabs. **Plan JSON** is exactly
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

## The test database

`docker/` builds a deliberately imperfect e-commerce schema — the flaws are
load-bearing, so don't "fix" them:

- `order_items` (1.2M rows) has **no index on `product_id`**, forcing hash joins
- `orders.status` has `STATISTICS 1` and is heavily skewed, so estimates are wrong
- `reviews` (250k rows) is **never `ANALYZE`d** — the planner works from default
  selectivity and misses by ~60×
- `work_mem` is 4MB, so realistic sorts spill (`external merge`, ~12MB of temp files)
- `events` is partitioned across 20 monthly partitions with no index on `customer_id`

Eight curated queries ship in `Samples/queries.json`, each targeting a specific
pathology; load them from the **Samples** menu in the query pane.

## Development

```bash
xcodebuild -project Loblolly.xcodeproj -scheme Loblolly test
./scripts/check_layering.py
./scripts/check_file_shape.py
```

159 tests run against plan JSON captured from the real container rather than
hand-written fixtures, so the parser is exercised against exactly what Postgres
17 emits. The whole suite finishes in under half a second.

That speed comes from the layering: the test target compiles the `Model`,
`Analysis`, `Layout` and `Query` sources directly. Those layers depend only on
Foundation, so tests need no host app, no PostgresNIO and no window server.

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

Environment hooks for demos and screenshots:

| Variable | Effect |
|---|---|
| `LOBLOLLY_DEMO_PLAN=<name>` | load a bundled plan from `Samples/` — no database needed |
| `LOBLOLLY_AUTORUN=1` | run the current query on launch |
| `LOBLOLLY_SELECT=<id>` | select a node on launch |

### Layout

```
Sources/Loblolly/
  Model/      JSON decoding, plan tree, per-node metrics, formatting,
              palettes and their derived roles
  Analysis/   diagnostic rules, prose summary generation
  Layout/     tidy-tree geometry
  Query/      SQL lexer, plan↔query linking, statement classification
  Database/   PostgresNIO connection, EXPLAIN execution, Keychain
  Design/     Theme (palette -> SwiftUI), ThemeManager, depth/elevation model
  Views/      SwiftUI canvas, panes, NSTextView-backed SQL editor

Tests/LoblollyTests/   fixtures captured from the live container
Samples/                plan JSON + curated problem queries
                        (rule-*.json force one diagnostic each)
Themes/                 the ten bundled palettes
docker/                 test database: schema, seed, deliberate flaws
scripts/                check_layering.py, check_file_shape.py
CLAUDE.md               project rules
```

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
  list. Fine at the ≤18 nodes these fixtures produce.
