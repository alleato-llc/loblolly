#!/usr/bin/env python3
"""Fails when a lock file pins a dependency that was only just published.

A release that was tampered with is mostly found out and withdrawn within days, so
waiting a week before taking one keeps out most of them. This reads the versions out
of every lock file here and asks where they came from when each was published:

    rust/Cargo.lock, rust/crates/loblolly-gui/Cargo.lock    index.crates.io
    site/package-lock.json                                  registry.npmjs.org
    swift/*/Package.resolved, where there is one            api.github.com

For one that is too young it names the newest version of the same major that is old
enough. To take it:

    cargo update -p NAME --precise VERSION
    npm install NAME@VERSION

A fix for a security hole may be worth taking at once: name it with --allow, and say
why in the commit.

Swift packages have no registry that dates a release, so for those it is the date of
the commit. Set GITHUB_TOKEN if GitHub says there were too many requests.
"""

import argparse
import http.client
import json
import os
import re
import sys
import threading
import time
import tomllib
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NOW = datetime.now(timezone.utc)


# Each worker keeps its connections open. There are hundreds of packages, and a new
# connection for every one gets the machine refused.
WORKERS = 6
KEPT = threading.local()


def fetch(host, path):
    headers = {"User-Agent": "dependency-age-check"}
    token = os.environ.get("GITHUB_TOKEN")
    if token and host == "api.github.com":
        headers["Authorization"] = f"Bearer {token}"
    connections = KEPT.__dict__
    for attempt in range(4):
        try:
            connection = connections.setdefault(
                host, http.client.HTTPSConnection(host, timeout=30))
            connection.request("GET", path, headers=headers)
            answer = connection.getresponse()
            body = answer.read().decode()
            if answer.status == 200:
                return body
            problem = f"{host} answered {answer.status}"
            if answer.status < 500 and answer.status != 429:
                break
        except (OSError, http.client.HTTPException) as error:
            problem = f"{host}: {error}"
        connections.pop(host).close()
        time.sleep(2 ** attempt)
    raise LookupError(problem)


def crate_times(name):
    """Versions of a crate with when they were published, but for withdrawn ones."""
    lower = name.lower()
    folder = {1: "1", 2: "2", 3: f"3/{lower[:1]}"}.get(len(lower), f"{lower[:2]}/{lower[2:4]}")
    lines = fetch("index.crates.io", f"/{folder}/{lower}").splitlines()
    entries = [json.loads(line) for line in lines]
    return {e["vers"]: e.get("pubtime") for e in entries}, {
        e["vers"] for e in entries if e["yanked"]}


def npm_times(name):
    entry = json.loads(fetch("registry.npmjs.org", "/" + urllib.parse.quote(name, safe="@")))
    withdrawn = {v for v, about in entry.get("versions", {}).items() if about.get("deprecated")}
    return {v: t for v, t in entry["time"].items() if v in entry["versions"]}, withdrawn


def swift_times(name):
    repository, revision, version = name
    commit = json.loads(fetch("api.github.com", f"/repos/{repository}/commits/{revision}"))
    return {version: commit["commit"]["committer"]["date"]}, set()


def locked():
    """Every pinned version, as (lock file, where it is from, name, version)."""
    for path in sorted(ROOT.glob("rust/**/Cargo.lock")):
        for package in tomllib.loads(path.read_text())["package"]:
            # Those with no source are in this repository or beside it.
            if "source" in package:
                yield path, crate_times, package["name"], package["version"]
    for path in [ROOT / "site/package-lock.json"]:
        for place, package in json.loads(path.read_text())["packages"].items():
            if "node_modules/" in place and "version" in package:
                name = package.get("name") or place.rpartition("node_modules/")[2]
                yield path, npm_times, name, package["version"]
    for path in sorted(ROOT.glob("swift/*/Package.resolved")):
        for pin in json.loads(path.read_text())["pins"]:
            state = pin["state"]
            repository = re.sub(r"^https://github\.com/|\.git$", "", pin["location"])
            version = state.get("version") or state["revision"][:7]
            yield path, swift_times, (repository, state["revision"], version), version


def age(published):
    return (NOW - datetime.fromisoformat(published.replace("Z", "+00:00"))).total_seconds() / 86400


def major(version):
    """What has to stay the same for a version to be a stand-in: `1`, or `0.4`."""
    parts = version.split("+")[0].split(".")
    return parts[:1] if parts[0] != "0" else parts[:2]


def older(version, times, withdrawn, days):
    def key(text):
        return [int(n) for n in text.split("+")[0].split(".")]
    usable = [v for v, published in times.items()
              if re.fullmatch(r"\d+\.\d+\.\d+(\+.*)?", v) and v not in withdrawn
              and published and age(published) >= days and major(v) == major(version)]
    return max(usable, key=key, default=None)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--days", type=float, default=7, help="the least age (default 7)")
    parser.add_argument("--allow", action="append", default=[], metavar="NAME",
                        help="let this one be young")
    options = parser.parse_args()

    pins = sorted(set(locked()), key=str)
    sources = sorted({(source, name) for _, source, name, _ in pins}, key=str)
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        def ask(one):
            source, name = one
            try:
                return source(name)
            except (LookupError, ValueError) as error:
                return error
        answers = dict(zip(sources, pool.map(ask, sources)))

    young, unknown = [], []
    for path, source, name, version in pins:
        answer = answers[source, name]
        shown = name[0] if isinstance(name, tuple) else name
        where = f"{path.relative_to(ROOT)}: {shown} {version}"
        if isinstance(answer, Exception):
            unknown.append(f"{where}: {answer}")
            continue
        times, withdrawn = answer
        if not times.get(version):
            unknown.append(f"{where}: no publishing date is given")
        elif age(times[version]) < options.days and shown not in options.allow:
            instead = older(version, times, withdrawn, options.days)
            young.append(f"{where} is {age(times[version]):.1f} days old"
                         + (f"; {instead} is old enough" if instead else ""))

    for line in unknown:
        print(f"not known: {line}")
    for line in young:
        print(f"too young: {line}")
    print(f"{len(pins)} pinned versions, {len(young)} younger than {options.days:g} days, "
          f"{len(unknown)} not known")
    # One that cannot be dated has not been found old enough.
    return 1 if young or unknown else 0


if __name__ == "__main__":
    sys.exit(main())
