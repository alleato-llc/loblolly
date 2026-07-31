#!/usr/bin/env python3
"""Fails when a source file has grown past what one file should hold.

See CLAUDE.md. Two axes, because they catch different things:

  1. No file over 500 lines.
  2. No file with more than 2 primary types once it is over 300 lines.

The second axis is the one that matters. Line count finds files that are merely
long; type count finds files that have quietly become responsible for several
unrelated things — which is how `SQLInspector` ended up living inside the query
linker, and a Keychain wrapper inside connection settings.

A "primary type" is a top-level struct/enum/class/actor/protocol. Extensions do
not count: decomposing one entity across an extension is fine, and often the
point.
"""

import re
import sys
from pathlib import Path

SWIFT = Path(__file__).resolve().parent.parent

MAX_LINES = 500
MAX_TYPES = 2
TYPES_APPLY_OVER = 300

RED = "\033[31m"
GREEN = "\033[32m"
RESET = "\033[0m"

DECL = re.compile(
    r"^(?:@\w+\s+)*(?:public |private |internal |fileprivate )?"
    r"(?:struct|enum|final class|class|actor|protocol)\s+(\w+)"
)


def sources():
    """Every Swift file the rule applies to: production code only."""
    return [
        path
        for path in sorted(SWIFT.rglob("*.swift"))
        if ".build" not in path.parts
        and "Tests" not in path.parts
        and not path.name.startswith("Package")
    ]


def main():
    failures = []
    files = sources()

    for path in files:
        lines = path.read_text().split("\n")
        types = [m.group(1) for line in lines if (m := DECL.match(line))]
        rel = path.relative_to(SWIFT)

        if len(lines) > MAX_LINES:
            failures.append((rel, f"{len(lines)} lines (max {MAX_LINES})", types))
        elif len(types) > MAX_TYPES and len(lines) > TYPES_APPLY_OVER:
            failures.append((
                rel,
                f"{len(types)} primary types in {len(lines)} lines "
                f"(max {MAX_TYPES} once over {TYPES_APPLY_OVER})",
                types,
            ))

    if failures:
        print(f"{RED}✘ file shape{RESET}")
        for path, why, types in failures:
            print(f"    {path}")
            print(f"        {why}")
            print(f"        types: {', '.join(types)}")
        print()
        print(
            f"{RED}File shape check failed.{RESET} Split by responsibility — one "
            "file per domain actor. See CLAUDE.md."
        )
        return 1

    print(
        f"{GREEN}✔ file shape clean{RESET} — {len(files)} files within "
        f"{MAX_LINES} lines and {MAX_TYPES} types"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
