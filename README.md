# Loblolly

Tooling for reading Postgres `EXPLAIN` and `EXPLAIN ANALYZE` output: a plan
graph where severity and cost are encoded as depth, a written explanation of
what the planner did and why, a two-way link between the plan and the SQL that
produced it — and, underneath, the document the server actually sent, the rows
the statement returned, and a psql-style console against the same connection.

## The name

*Loblolly* began as British nautical slang for a thick gruel — *lob*, to bubble;
*lolly*, broth — and drifted into meaning a mudhole, a boggy low spot. The pine
took the name because it colonises exactly that ground: wet bottomland nobody
else wants. Which is a fair description of an `EXPLAIN` plan before you have
tooling for it. It's a mire; this is the thing that thrives in it.

The shape fits too. A query plan is a tree that executes at the leaves and flows
up to a single root that returns your rows, and a loblolly has one unambiguous
trunk with the crown on top. The plan tree and the pine are the same drawing.

## Implementations

| Directory | Status |
|---|---|
| [`swift/`](swift/) | Native macOS app, and a terminal tool. Complete. |
| [`rust/`](rust/) | The terminal tool, report and explorer, and a window on [rime](https://github.com/alleato-llc/rime). |

## Layout

```
docker/      the test database: schema, seed, deliberate flaws
fixtures/    plan JSON captured from Postgres, plus the sample queries
themes/      the ten colour palettes
docs/        material every implementation has to agree on
site/        the landing page — an Astro site, like the siblings'
swift/       the Swift implementation
rust/        the Rust implementation
scripts/     parity.py, which checks that the two agree, and dependency_age.py,
             which keeps out dependencies published in the last week
```

`docker/`, `fixtures/` and `themes/` sit at the root rather than inside an
implementation because they are the contract between implementations. A second
port should parse byte-identical plan JSON, ship the same palettes, and test
against the same database — otherwise "the same tool in another language" is
not a claim anyone can check.

## The test database

`docker/` builds a deliberately imperfect e-commerce schema, about 3.5M rows.
Its flaws are load-bearing and should not be "fixed": a missing index on
`order_items.product_id`, a statistics target of 1 on `orders.status`, a
`reviews` table that is never `ANALYZE`d, and `work_mem` at 4MB so realistic
sorts spill to disk. Each one produces a specific pathology the analysis is
meant to catch.

```bash
cd docker && docker compose up -d     # seeds in about a minute
```

## Getting started

See [`swift/README.md`](swift/README.md) or [`rust/README.md`](rust/README.md).

Pushing a tag like `v0.1.0` builds the terminal tools for macOS and Linux and puts them
in a draft release with a `SHA256SUMS`. To check a download:

```bash
shasum -a 256 --check --ignore-missing SHA256SUMS
```

They are not signed, so macOS stops one downloaded with a browser until
`xattr -d com.apple.quarantine loblolly`. The Linux ones need OpenSSL 3.

## Conventions

Repo-wide rules are in [`CLAUDE.md`](CLAUDE.md); rules specific to an
implementation live with it, in `swift/CLAUDE.md` and `rust/CLAUDE.md`.

## License

MIT. See [LICENSE](LICENSE).
