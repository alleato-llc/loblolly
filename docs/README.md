# docs

Material that is not specific to any one implementation. If a second port
disagrees with something in here, one of the two has a bug.

| | |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | The engine/host boundary, the plan model, the `EXPLAIN` semantics a port has to get right, the diagnostics catalogue, and the traps past the plan itself — running a statement safely, reading result cells, what a console owes the user |
| [PALETTE.md](PALETTE.md) | The theme JSON format and the rules for deriving everything the nine roles do not cover |

Implementation-specific documentation lives with the implementation:
[`swift/README.md`](../swift/README.md), [`rust/README.md`](../rust/README.md).
