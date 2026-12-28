# Loblolly — Rust implementation

`loblolly` prints a Postgres query plan in a form meant to be read, and
`loblolly --tui` lets you walk around in one.

```bash
cd rust && cargo build --release           # target/release/loblolly

loblolly plan.json                         # a saved plan
psql -XAt -c "EXPLAIN (ANALYZE, FORMAT JSON) SELECT ..." | loblolly
loblolly -d postgres://user@host/db -c "SELECT ..."
loblolly --test-db -f query.sql --tui      # the database in docker/
```

`--only plan,stages` prints some sections, `--estimate` plans without running,
and `--help` has the rest. Connections come from options, a URL, or the usual
`PGHOST`, `PGPASSWORD` and so on; `~/.pgpass` and Unix sockets are not read.

A query is run to be measured, inside a transaction that is never committed. That
undoes its changes to tables, not to sequences.

## Status

The report and the explorer do what the Swift tool's do, and show the same. Not
here yet: a GUI.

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

## Layout

| Crate | |
|---|---|
| `loblolly-engine` | Reads the plan and decides what it means. No database, no screen |
| `loblolly-postgres` | Runs `EXPLAIN` and rolls back |
| `loblolly-cli` | The `loblolly` command: the report, and the explorer in `src/tui/` |

TLS is the operating system's own (`native-tls`), so on Linux building needs
OpenSSL's headers. Certificates are always checked, and a server whose
certificate is not trusted is refused, with `sslmode=prefer` too.

## Tests

```bash
cargo test                      # no database needed
../scripts/parity.py --live     # against the Swift tool; build both first
```
