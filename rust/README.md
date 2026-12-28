# Loblolly — Rust implementation

`loblolly` prints a Postgres query plan in a form meant to be read.

```bash
cd rust && cargo build --release           # target/release/loblolly

loblolly plan.json                         # a saved plan
psql -XAt -c "EXPLAIN (ANALYZE, FORMAT JSON) SELECT ..." | loblolly
loblolly -d postgres://user@host/db -c "SELECT ..."
loblolly --test-db -f query.sql            # the database in docker/
```

`--only plan,stages` prints some sections, `--estimate` plans without running,
and `--help` has the rest. Connections come from options, a URL, or the usual
`PGHOST`, `PGPASSWORD` and so on; `~/.pgpass` and Unix sockets are not read.

A query is run to be measured, inside a transaction that is never committed. That
undoes its changes to tables, not to sequences.

## Status

The report does what the Swift tool's does, and prints the same. Not here yet:
the explorer (`--tui`) and a GUI.

## Layout

| Crate | |
|---|---|
| `loblolly-engine` | Reads the plan and decides what it means. No database, no screen |
| `loblolly-postgres` | Runs `EXPLAIN` and rolls back |
| `loblolly-cli` | The `loblolly` command |

TLS is the operating system's own (`native-tls`), so on Linux building needs
OpenSSL's headers. Certificates are always checked, and a server whose
certificate is not trusted is refused, with `sslmode=prefer` too.

## Tests

```bash
cargo test                      # no database needed
../scripts/parity.py --live     # against the Swift tool; build both first
```
