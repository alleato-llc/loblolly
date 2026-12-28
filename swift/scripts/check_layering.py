#!/usr/bin/env python3
"""Fails when business logic appears in the view layer.

See CLAUDE.md. Views render; they do not decide. This catches the mechanical
cases -- domain vocabulary and domain thresholds leaking into SwiftUI or the terminal -- and is
deliberately impossible to suppress inline, so a hit means restructure.
"""

import re
import sys
from pathlib import Path

SWIFT = Path(__file__).resolve().parent.parent
VIEWS = [
    SWIFT / "App" / "Sources" / "Views",
    SWIFT / "Terminal" / "Sources" / "LoblollyTerminal" / "Views",
]

RED = "\033[31m"
GREEN = "\033[32m"
RESET = "\033[0m"

# Each rule is (description, pattern, exclusion). A line is a violation when it
# matches `pattern` and does not match `exclusion`.
RULES = [
    (
        # EXPLAIN JSON keys. Views go through Model accessors instead.
        "EXPLAIN JSON keys referenced in a view",
        re.compile(r"\.raw\["),
        None,
    ),
    (
        # Domain thresholds. Views take a Severity, not a number to compare.
        # Excludes anything on a line that is plainly layout.
        "Domain threshold compared in a view",
        re.compile(
            r"(estimationFactor|actualLoops|planRows|actualRows|share|factor)"
            r"[^a-zA-Z]*(>=|<=|>|<)[ \t]*[0-9]"
        ),
        re.compile(
            r"font|frame|padding|size:|width|height|spacing|opacity|radius"
            r"|lineLimit|zoom|scale"
        ),
    ),
    (
        # Selecting or ranking within a domain collection. Which rows matter, and
        # in what order, is an Analysis concern -- the view renders the sequence
        # it is handed. `[ ({]` so trailing-closure spellings count too:
        # `findings.filter { ... }` is the idiomatic form and was invisible to
        # this rule while it only looked for `(`.
        "Domain data selected or ranked in a view",
        re.compile(
            r"(allNodes|glossary|findings|conditions|metrics)\b.*"
            r"\.(filter|sorted|min|max|first|last|prefix|suffix|reduce|contains|drop(First|Last))"
            r"[ \t]*[({]"
        ),
        None,
    ),
    (
        # `.filter`/`.sorted` anywhere in a view, whatever the receiver is
        # called. The rule above needs a domain noun on the same line, which
        # misses both a locally-named binding (`entries`, `extras`) and a
        # multi-line chain, where the receiver sits on the previous line -- that
        # is exactly how a `node.raw` filter survived in the inspector. These
        # two members are narrow enough that a receiver-blind check does not
        # produce noise: a view has no business reordering or subsetting
        # anything it is handed, domain data or not.
        "Collection filtered or sorted in a view",
        re.compile(r"\.(filter|sorted)[ \t]*[({]"),
        None,
    ),
    (
        # Parsing server or plan text.
        "Server output parsed in a view",
        re.compile(r"\.(split|components)\(separatedBy|\.split\(separator"),
        None,
    ),
]


def violations(pattern, exclusion, root):
    """Every (path, line number, line) under `root` that trips this rule."""
    hits = []
    for path in sorted(root.rglob("*.swift")):
        for number, line in enumerate(path.read_text().splitlines(), start=1):
            if pattern.search(line) and not (exclusion and exclusion.search(line)):
                hits.append((path.relative_to(SWIFT), number, line))
    return hits


def main():
    for root in VIEWS:
        if not root.is_dir():
            print(f"{RED}✘ {root} not found{RESET}", file=sys.stderr)
            return 1

    failed = False
    for description, pattern, exclusion in RULES:
        hits = [hit for root in VIEWS for hit in violations(pattern, exclusion, root)]
        if not hits:
            continue
        failed = True
        print(f"\n{RED}✘ {description}{RESET}")
        for path, number, line in hits:
            print(f"    {path}:{number}:{line.strip()}")

    if failed:
        print(
            f"\n{RED}Layering check failed.{RESET} Move the logic into "
            "Model/, Analysis/, Layout/ or Query/ — see CLAUDE.md."
        )
        return 1

    names = " or ".join(str(root.relative_to(SWIFT)) for root in VIEWS)
    print(f"{GREEN}✔ layering clean{RESET} — no business logic found in {names}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
