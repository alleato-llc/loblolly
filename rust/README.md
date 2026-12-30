# Loblolly — Rust implementation

`loblolly` prints a Postgres query plan in a form meant to be read, and
`loblolly --tui` lets you walk around in one. `loblolly-gui` is a window with the
plan as a graph.

```bash
cd rust && cargo build --release           # target/release/loblolly

loblolly plan.json                         # a saved plan
psql -XAt -c "EXPLAIN (ANALYZE, FORMAT JSON) SELECT ..." | loblolly
loblolly -d postgres://user@host/db -c "SELECT ..."
loblolly --test-db -f query.sql --tui      # the database in docker/
```

The rules can be turned off and their limits moved in `~/.config/loblolly/rules.json`,
for example `{"off": ["jitOverhead"], "heapFetches": {"minFetches": 5000}}`.
`--rules PATH` takes another file and `--default-rules` ignores yours. The limits are
listed in [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md#settings). The window has
them behind its "Rules…" button, in the same file.

`--only plan,stages` prints some sections, `--estimate` plans without running,
and `--help` has the rest. Connections come from options, a URL, or the usual
`PGHOST`, `PGPASSWORD` and so on, with `~/.pgpass` for the password. A host that
starts with a slash is the directory of a Unix socket.

A query is run to be measured, inside a transaction that is never committed. That
undoes its changes to tables, not to sequences.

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

## Status

The report and the explorer do what the Swift tool's do, and show the same.

The window has the Swift app's query, breakdown, graph and analysis. It does not
have its result rows, console, glossary, introduction or menu of `EXPLAIN`
options, and it keeps no password: it has to be in `~/.pgpass` or given again each
time. Several queries at once, parameters, comparisons, `--nested` and the list of
foreign keys are the terminal tool's only. It has been run on macOS only.

## Explorer

| View | |
|---|---|
| 1 Nodes | The plan tree, the figures behind the selected node, and the part of the query it answers for |
| 2 Stages | Groups of nodes that run together, in the order they finish |
| 3 Pipeline | Parse, analyse, rewrite, plan and execute, with times where they were measured |
| 4 Findings | What is wrong, and what to do about it |

`↑↓` select, `tab` changes view, `space` and `b` scroll the detail, `s` lists the
slowest nodes first, `⏎` opens the node behind a stage or finding, `?` lists the
keys and `q` quits. `--light` is for light terminals.

A plan can be piped in: keys are then read from the terminal itself.

## Window

It needs the sibling [`rime`](https://github.com/alleato-llc/rime) checkout next to
this repo, with its graph and code editor, so it is a workspace of its own and
`cargo build` in `rust/` leaves it alone.

```bash
cd rust/crates/loblolly-gui && cargo run --release            # or: -- plan.json
```

| | |
|---|---|
| `⌘↩` | Explain: plan the query and do not run it |
| `⇧⌘↩` | Explain Analyze: run it, in a transaction that is rolled back |
| `⌘O`, or drop a file | Open a plan |
| `⇧⌘V` | Read a plan from the clipboard |
| `⌘S` | Save the plan and its query in one file |

`Ctrl` takes the place of `⌘` elsewhere. Clicking a node marks its part of the
query, and clicking a table in the query (its alias, if it has one) finds its node.
A plan that comes without its query is taken to belong to the one in the editor.

The theme and the connection, without its password, are kept in
`~/.config/loblolly/window.json`.

`LOBLOLLY_SHOT=out.png` makes the app save a picture of its window and quit, and
`LOBLOLLY_SHOT_RUN=1` makes it run the query first.

## Layout

| Crate | |
|---|---|
| `loblolly-engine` | Reads the plan and decides what it means. No database, no screen |
| `loblolly-postgres` | Runs `EXPLAIN` and rolls back |
| `loblolly-cli` | The `loblolly` command: the report, and the explorer in `src/tui/` |
| `loblolly-gui` | The window. Not part of the workspace |

TLS is the operating system's own (`native-tls`), so on Linux building needs
OpenSSL's headers. Certificates are always checked, and a server whose
certificate is not trusted is refused, with `sslmode=prefer` too.

## Tests

```bash
cargo test                      # no database needed
../scripts/parity.py --live     # against the Swift tool; build both first

cd crates/loblolly-gui
cargo test                               # sessions, clicked through without a window
cargo test --test live -- --ignored      # needs the database in docker/
LOBLOLLY_GUI_SHOTS=/some/dir cargo test --test gui -- --ignored   # pictures to look at
```
