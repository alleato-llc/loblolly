#!/usr/bin/env python3
"""Captures the landing page's pictures of everything but the Mac app.

    site/scripts/captures.py

Build `rust/` and `rust/crates/loblolly-gui` first. It shows the plan and the query
that swift/scripts/screenshots.py does, so the page compares like with like, and
reads no settings of yours. It needs tmux, and opens the window twice for a moment.

Writes, once for each appearance:

  public/screenshots/window-<light|dark>.png   the Rust window, taken by itself
  src/captures/<explorer|report>-<light|dark>.html
                                               what the terminal tool put on a real
                                               terminal, as text and colors
"""

import html
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SITE = Path(__file__).resolve().parents[1]
ROOT = SITE.parent
TOOL = ROOT / "rust/target/debug/loblolly"
WINDOW = ROOT / "rust/crates/loblolly-gui/target/debug/loblolly-gui"
WIDTH = 2000  # pixels, as the Mac app's
# As many as fill a frame of that shape. global.css sizes the text by COLUMNS.
COLUMNS, ROWS = 140, 42
SOCKET = f"loblolly-captures-{os.getpid()}"
# The slowest node, which is the one the Mac app starts on too.
KEYS_TO_HOTSPOT = ["Down"] * 6


def tmux(*arguments):
    return subprocess.run(["tmux", "-f", "/dev/null", "-L", SOCKET, *arguments],
                          capture_output=True, text=True, check=True).stdout


def settled(session):
    """The screen, once it has stopped changing."""
    last = None
    for _ in range(100):
        time.sleep(0.1)
        now = tmux("capture-pane", "-e", "-p", "-t", session)
        if now == last and now.strip():
            return now
        last = now
    sys.exit(f"{session}: the screen never settled")


def style_after(codes, style):
    """Applies one escape sequence's numbers to (color, background, bold, dim)."""
    color, background, bold, dim = style
    codes = [int(code or 0) for code in codes.split(";")]
    while codes:
        code = codes.pop(0)
        if code == 0:
            color = background = None
            bold = dim = False
        elif code == 1:
            bold = True
        elif code == 2:
            dim = True
        elif code == 22:
            bold = dim = False
        elif code in (38, 48):
            if codes[0] == 2:
                value, codes = "#%02x%02x%02x" % tuple(codes[1:4]), codes[4:]
            else:
                value, codes = f"var(--ansi-{codes[1]})", codes[2:]
            if code == 38:
                color = value
            else:
                background = value
        elif code == 39:
            color = None
        elif code == 49:
            background = None
        elif 30 <= code <= 37:
            color = f"var(--ansi-{code - 30})"
        elif 90 <= code <= 97:
            color = f"var(--ansi-{code - 82})"
        else:
            sys.exit(f"no idea what escape code {code} looks like")
    return color, background, bold, dim


def to_html(screen):
    style, parts = (None, None, False, False), []
    for codes, text in re.findall(r"\x1b\[([\d;]*)m|([^\x1b]+)", screen.rstrip("\n")):
        if not text:
            style = style_after(codes, style)
            continue
        color, background, bold, dim = style
        rules = [color and f"color:{color}", background and f"background:{background}",
                 bold and "font-weight:700", dim and "opacity:.65"]
        css = ";".join(rule for rule in rules if rule)
        text = html.escape(text, quote=False)
        parts.append(f'<span style="{css}">{text}</span>' if css else text)
    return "".join(parts) + "\n"


def terminal(name, mode, plan):
    session = f"{name}-{mode}"
    command = [TOOL, "--default-rules", plan]
    if name == "explorer":
        command += ["--tui"] + (["--light"] if mode == "light" else [])
    else:
        # What fits. The stages and the pipeline are left to the explorer.
        command += ["--only", "summary,plan,findings"]
    # The shell stays, so that the report is still there to be read.
    line = f"clear; COLORTERM=truecolor {shlex.join(map(str, command))}; exec sleep 60"
    tmux("new-session", "-d", "-s", session, "-x", str(COLUMNS), "-y", str(ROWS), line)
    screen = settled(session)
    if name == "explorer":
        tmux("send-keys", "-t", session, *KEYS_TO_HOTSPOT)
        time.sleep(0.5)
        screen = settled(session)
    target = SITE / "src/captures" / f"{name}-{mode}.html"
    target.parent.mkdir(exist_ok=True)
    target.write_text(to_html(screen))
    return target


def window(mode, plan, directory):
    config = Path(directory) / mode
    (config / "loblolly").mkdir(parents=True)
    theme = {"theme": f"Loblolly {mode.capitalize()}"}
    (config / "loblolly/window.json").write_text(json.dumps(theme))
    target = SITE / "public/screenshots" / f"window-{mode}.png"
    subprocess.run([WINDOW, plan], check=True, timeout=60, env={
        **os.environ, "LOBLOLLY_SHOT": str(target), "XDG_CONFIG_HOME": str(config)})
    subprocess.run(["sips", "--resampleWidth", str(WIDTH), target],
                   check=True, stdout=subprocess.DEVNULL)
    return target


def main():
    for binary in (TOOL, WINDOW):
        if not binary.exists():
            sys.exit(f"{binary} is not built")
    with tempfile.TemporaryDirectory() as directory:
        document = json.loads((ROOT / "fixtures/plans/sample-plan-limit.json").read_text())
        queries = json.loads((ROOT / "fixtures/queries.json").read_text())["queries"]
        document[0]["Query Text"] = queries[0]["sql"]
        plan = Path(directory) / "plan.json"
        plan.write_text(json.dumps(document))
        jobs = [(terminal, name, mode, plan)
                for name in ("explorer", "report") for mode in ("light", "dark")]
        jobs += [(window, mode, plan, directory) for mode in ("light", "dark")]
        try:
            with ThreadPoolExecutor() as pool:
                for target in pool.map(lambda job: job[0](*job[1:]), jobs):
                    print(f"{target.name}  {target.stat().st_size // 1024} kB")
        finally:
            subprocess.run(["tmux", "-L", SOCKET, "kill-server"], capture_output=True)


if __name__ == "__main__":
    main()
