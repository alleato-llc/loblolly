#!/usr/bin/env python3
"""Captures the landing page's screenshots from the real app.

    scripts/screenshots.py path/to/Loblolly.app

Writes site/public/screenshots/<view>-<light|dark>.png. Each view is one launch of the
app through its environment hooks, with preferences overridden on the command
line, so nothing you have set is changed.

The `rows` view runs a sample query, so it needs the test database from docker/
and the app's connection pointed at it; the title bar shows the connection's
host and database name. The terminal needs the Screen Recording permission.
"""

import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

OUTPUT = Path(__file__).resolve().parents[2] / "site" / "public" / "screenshots"
WIDTH = 2000  # pixels: twice the widest the page shows them

PLAN = {"LOBLOLLY_DEMO_PLAN": "sample-plan-limit"}
NO_OUTPUT_PANEL = ["-dev.loblolly.layout.collapsed", "(output)"]
VIEWS = {
    "plan": (PLAN, NO_OUTPUT_PANEL),
    "node": ({**PLAN, "LOBLOLLY_SELECT": "6"}, NO_OUTPUT_PANEL),
    "rows": ({"LOBLOLLY_AUTORUN": "1"}, ["-dev.loblolly.run.collectRows", "YES"]),
}

# Window numbers are only available from CoreGraphics. AppKit keeps an
# off-screen helper window as well, hence the filter.
FIND_WINDOW = """
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
for window in all as! [[String: Any]] where window["kCGWindowOwnerPID"] as? Int == pid {
    let bounds = window["kCGWindowBounds"] as! [String: Any]
    if (bounds["Width"] as! Double) >= 1000 { print(window["kCGWindowNumber"]!) }
}
"""


def capture(binary, finder, name, mode):
    environment, arguments = VIEWS[name]
    target = OUTPUT / f"{name}-{mode}.png"
    app = subprocess.Popen(
        [binary, "-dev.loblolly.appearanceMode", mode,
         "-dev.loblolly.hasSeenWalkthrough", "YES", *arguments],
        env={**os.environ, **environment},
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        # Long enough for the query and for the canvas to finish animating.
        time.sleep(4)
        windows = subprocess.run(
            [finder, str(app.pid)], capture_output=True, text=True, check=True).stdout.split()
        if not windows:
            sys.exit(f"{target.name}: the app opened no window")
        subprocess.run(["screencapture", "-x", "-o", f"-l{windows[0]}", target], check=True)
        subprocess.run(["sips", "--resampleWidth", str(WIDTH), target],
                       check=True, stdout=subprocess.DEVNULL)
    finally:
        app.terminate()
        app.wait()
    print(f"{target.name}  {target.stat().st_size // 1024} kB")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = Path(sys.argv[1]) / "Contents" / "MacOS" / "Loblolly"
    if not binary.exists():
        sys.exit(f"no app at {sys.argv[1]}")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as directory:
        source, finder = Path(directory) / "find.swift", Path(directory) / "find"
        source.write_text(FIND_WINDOW)
        subprocess.run(["swiftc", source, "-o", finder], check=True)
        for mode in ("light", "dark"):
            for name in VIEWS:
                capture(binary, finder, name, mode)


if __name__ == "__main__":
    main()
