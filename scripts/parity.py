#!/usr/bin/env python3
"""Checks that the Swift and Rust implementations say the same about a plan.

Runs both `loblolly` commands on the same input and compares the reports byte
for byte: every plan in fixtures/, copies of them with figures changed at random
(the captured plans do not reach every rule or limit), and, with --live, the
sample queries planned by the test database.

Live queries are only estimated. Two runs of one query take different times, so
there is nothing to compare; both read the server's answer with the code that
the fixtures have already been through.

Build both first:
    (cd swift/Terminal && swift build)
    (cd rust && cargo build)
"""

import argparse
import copy
import difflib
import json
import os
import random
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLS = {
    "swift": ROOT / "swift/Terminal/.build/debug/loblolly",
    "rust": ROOT / "rust/target/debug/loblolly",
}
# Left out of live comparisons: they contain measured times.
UNTIMED = "plan,stages,findings"

# Keys a rule looks at that a captured plan may not have, with typical sizes.
EXTRA = {
    "Seq Scan": {"Rows Removed by Filter": 1e5},
    "Index Scan": {"Rows Removed by Filter": 1e5},
    "Index Only Scan": {"Heap Fetches": 1e3},
    "Bitmap Heap Scan": {"Lossy Heap Blocks": 1e3, "Rows Removed by Index Recheck": 1e5},
    "Nested Loop": {"Rows Removed by Join Filter": 1e6},
    "Hash Join": {"Rows Removed by Join Filter": 1e6, "Temp Written Blocks": 1e4},
    "Hash": {"Hash Batches": 4, "Original Hash Batches": 2, "Peak Memory Usage": 4e3},
    "Sort": {"Sort Space Used": 6e4},
    "Memoize": {"Cache Hits": 1e3, "Cache Misses": 1e3},
    "Gather": {"Workers Planned": 2, "Workers Launched": 1},
}
ANYWHERE = {"Shared Read Blocks": 1e4, "I/O Read Time": 50, "Temp Written Blocks": 1e4}

# Kinds of node that can stand in for each other without changing the plan's
# shape. Some never turn up in a captured plan.
ALIKE = [
    ["Seq Scan", "Index Scan", "Index Only Scan", "Bitmap Heap Scan", "Sample Scan"],
    ["Sort", "Materialize", "Memoize", "Incremental Sort", "Limit", "SetOp", "WindowAgg"],
]


def run(tool, arguments):
    environment = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
    result = subprocess.run(
        [TOOLS[tool], *arguments], capture_output=True, env=environment,
        stdin=subprocess.DEVNULL, timeout=90)
    return result.returncode, result.stdout.decode(), result.stderr.decode()


def compare(case):
    """Returns the case's name and what differs, or None when nothing does."""
    name, arguments = case
    swift, rust = run("swift", arguments), run("rust", arguments)
    if swift[0] != rust[0]:
        return name, f"exit {swift[0]} against {rust[0]}\n{swift[2]}{rust[2]}"
    if swift[0] != 0:
        # The wording of an error is each implementation's own, but a run where
        # everything failed has compared nothing.
        return name, f"both failed\n{swift[2]}{rust[2]}"
    if swift[1] != rust[1]:
        return name, "\n".join(difflib.unified_diff(
            swift[1].splitlines(), rust[1].splitlines(), "swift", "rust", lineterm=""))
    return name, None


def mutate(plan, rng):
    """Changes a plan's figures without making it something Postgres never prints."""
    plan = copy.deepcopy(plan)
    top = plan[0]

    def scale(value):
        changed = value * 10 ** rng.uniform(-3, 3)
        return round(changed) if isinstance(value, int) else round(changed, 3)

    def near_a_limit(node):
        """Puts a pair of figures close to where a rule changes its mind, which
        numbers picked freely almost never are."""
        share = rng.choice([0.1, 0.25, 0.3, 0.5, 0.6, 0.9]) * rng.uniform(0.9, 1.1)
        rows, loops = node.get("Actual Rows"), node.get("Actual Loops")
        if not rows or not loops:
            return
        kind = node["Node Type"]
        if kind == "Memoize":
            lookups = rng.choice([900, 1100, 5000])
            node["Cache Hits"] = round(lookups * share)
            node["Cache Misses"] = lookups - node["Cache Hits"]
        elif kind == "Index Only Scan":
            node["Heap Fetches"] = round(rows * loops * share)
        elif kind in ("Sort", "Hash"):
            # Off by about as much as the limits on a bad estimate.
            error = rng.choice([10, 100, 1000]) * rng.uniform(0.9, 1.1)
            node["Plan Rows"] = max(1, round(rows / error))
        elif "Actual Total Time" in node and rng.random() < 0.5:
            node["Shared Read Blocks"] = rng.choice([900, 1100, 5000])
            node["I/O Read Time"] = round(node["Actual Total Time"] * loops * share, 3)
        else:
            total = rng.choice([1e4, 1e5, 5e5, 1e6]) * rng.uniform(0.9, 1.1)
            node["Actual Rows"] = max(1, round(total * (1 - share) / loops))
            node["Rows Removed by Filter"] = round(total * share / loops)

    def visit(node):
        for alike in ALIKE:
            if node["Node Type"] in alike and rng.random() < 0.3:
                node["Node Type"] = rng.choice(alike)
        for key, typical in {**EXTRA.get(node["Node Type"], {}), **ANYWHERE}.items():
            if rng.random() < 0.15:
                node[key] = scale(int(typical))
        for key, value in list(node.items()):
            is_figure = isinstance(value, (int, float)) and not isinstance(value, bool)
            if is_figure and rng.random() < 0.25:
                node[key] = scale(value)
            elif key == "Actual Loops" and rng.random() < 0.05:
                node[key] = 0
            elif key not in ("Node Type", "Plans") and rng.random() < 0.01:
                del node[key]
        if node["Node Type"] == "Sort" and rng.random() < 0.3:
            node.update({"Sort Method": "external merge", "Sort Space Type": "Disk"})
        if rng.random() < 0.3:
            near_a_limit(node)
        for child in node.get("Plans", []):
            visit(child)

    visit(top["Plan"])
    for key in ("Planning Time", "Execution Time"):
        if key in top and rng.random() < 0.5:
            top[key] = scale(top[key])
    if rng.random() < 0.2:
        top["Triggers"] = [
            {"Trigger Name": name, "Relation": "orders", "Time": scale(20.0), "Calls": 10}
            for name in ("audit", "check")]
    if rng.random() < 0.2:
        top["JIT"] = {"Functions": 12, "Timing": {"Total": scale(20.0)}}
    return plan


def cases(options, directory):
    fixtures = sorted((ROOT / "fixtures/plans").glob("*.json"))
    for path in fixtures + sorted((ROOT / "fixtures/rules").glob("*.json")):
        yield path.stem, [str(path)]
    rng = random.Random(options.seed)
    for number in range(options.mutations):
        source = rng.choice(fixtures)
        path = Path(directory) / f"{number}-{source.name}"
        path.write_text(json.dumps(mutate(json.loads(source.read_text()), rng)))
        yield f"mutation {number} of {source.stem}", [str(path)]
    if options.live:
        for query in json.loads((ROOT / "fixtures/queries.json").read_text())["queries"]:
            yield f"live: {query['name']}", [
                "--test-db", "--estimate", "--only", UNTIMED, "-c", query["sql"]]


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--mutations", type=int, default=3000, metavar="N",
                        help="altered plans to try (default 3000)")
    parser.add_argument("--seed", type=int, default=1, help="which ones (default 1)")
    parser.add_argument("--live", action="store_true",
                        help="also ask the test database in docker/")
    options = parser.parse_args()

    for name, path in TOOLS.items():
        if not path.exists():
            sys.exit(f"The {name} tool is not built: {path}")

    with tempfile.TemporaryDirectory() as directory:
        todo = list(cases(options, directory))
        with ThreadPoolExecutor(max_workers=max(2, (os.cpu_count() or 4) // 2)) as pool:
            results = list(pool.map(compare, todo))

    different = [(name, difference) for name, difference in results if difference]
    for name, difference in different[:5]:
        print(f"--- {name}\n{difference}\n")
    if len(different) > 5:
        print(f"... and {len(different) - 5} more\n")
    print(f"{len(results) - len(different)} of {len(results)} reports are identical")
    return 1 if different else 0


if __name__ == "__main__":
    sys.exit(main())
