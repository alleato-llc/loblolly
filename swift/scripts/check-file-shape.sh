#!/bin/bash
# Fails when a source file has grown past what one file should hold.
#
# See CLAUDE.md. Two axes, because they catch different things:
#
#   1. No file over 500 lines.
#   2. No file with more than 2 primary types once it is over 300 lines.
#
# The second axis is the one that matters. Line count finds files that are
# merely long; type count finds files that have quietly become responsible for
# several unrelated things — which is how `SQLInspector` ended up living inside
# the query linker, and a Keychain wrapper inside connection settings.
#
# A "primary type" is a top-level struct/enum/class/actor/protocol. Extensions
# do not count: decomposing one entity across an extension is fine, and often
# the point.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1   # swift/

MAX_LINES=500
MAX_TYPES=2
TYPES_APPLY_OVER=300

python3 - "$MAX_LINES" "$MAX_TYPES" "$TYPES_APPLY_OVER" <<'PY'
import re, sys, pathlib

max_lines, max_types, applies_over = (int(a) for a in sys.argv[1:4])
DECL = re.compile(r'^(?:@\w+\s+)*(?:public |private |internal |fileprivate )?'
                  r'(?:struct|enum|final class|class|actor|protocol)\s+(\w+)')

failures = []
sources = [p for p in sorted(pathlib.Path(".").rglob("*.swift"))
           if ".build" not in p.parts and "Tests" not in p.parts
           and not p.name.startswith("Package")]
for path in sources:
    lines = path.read_text().split("\n")
    types = [m.group(1) for line in lines if (m := DECL.match(line))]

    if len(lines) > max_lines:
        failures.append((path, f"{len(lines)} lines (max {max_lines})", types))
    elif len(types) > max_types and len(lines) > applies_over:
        failures.append((
            path,
            f"{len(types)} primary types in {len(lines)} lines "
            f"(max {max_types} once over {applies_over})",
            types))

if failures:
    print("\033[31m✘ file shape\033[0m")
    for path, why, types in failures:
        print(f"    {path}")
        print(f"        {why}")
        print(f"        types: {', '.join(types)}")
    print()
    print("\033[31mFile shape check failed.\033[0m Split by responsibility — one "
          "file per domain actor. See CLAUDE.md.")
    sys.exit(1)

count = len(sources)
print(f"\033[32m✔ file shape clean\033[0m — {count} files within "
      f"{max_lines} lines and {max_types} types")
PY
