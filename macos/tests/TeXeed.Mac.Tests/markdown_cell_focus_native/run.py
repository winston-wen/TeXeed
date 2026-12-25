#!/usr/bin/env python3
"""Exercise native Markdown cell exit followed by newer input in a hidden window."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import runpy
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = ROOT / "tests/performance-fixtures/markdown-cell-focus/two-tables.md"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before", help="Optional historical source commit for paired measurement")
    parser.add_argument("--historical", action="store_true", help="Record the current source's legacy focus behavior")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-markdown-cell-focus")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("Number of pairs must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O", "-j", "6")
    with ThreadPoolExecutor(max_workers=2) as pool:
        selected = pool.submit(build, ROOT, run / "candidate", "Probe.swift", flags, foreground=False)
        historical = None
        if args.before:
            previous = run / "previous"
            previous.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.before, "src/TeXeed.Mac"), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
            historical = pool.submit(build, previous, run / "before", "Probe.swift", flags, foreground=False)
        candidate = selected.result()
        baseline = historical.result() if historical else None

    original = FIXTURE.read_bytes()

    def run_case(executable, name, *, legacy=False):
        directory = run / name
        directory.mkdir()
        home = directory / "home"
        home.mkdir()
        fixture = directory / FIXTURE.name
        fixture.write_bytes(original)
        environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(directory / "core"),
                           TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        command = [executable, fixture, *(["--historical"] if legacy else [])]
        response = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=35)
        (directory / "probe.log").write_text(response.stdout + response.stderr, encoding="utf-8")
        if response.returncode:
            print(response.stderr, flush=True)
            response.check_returncode()
        assert fixture.read_bytes() == original, name
        return json.loads(response.stdout)

    def save(name, values):
        (run / (name + ".json")).write_text(json.dumps(values, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    save("functional", run_case(candidate, "functional", legacy=args.historical))
    if not baseline:
        return
    save("baseline-functional", run_case(baseline, "baseline-functional", legacy=True))
    pairs = []
    for index in range(args.pairs + 1):
        order = [("before", baseline), ("candidate", candidate)]
        if index % 2:
            order.reverse()
        samples = {name: run_case(path, f"{index:02}-{name}", legacy=name == "before") for name, path in order}
        if index:
            pairs.append(samples)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    keys = ("dispatchMS", "settledMS", "liveBytesChanged", "visibleControls")
    differences = {stage: {key: median(pair["candidate"][stage][key] - pair["before"][stage][key] for pair in pairs)
                           for key in keys} for stage in pairs[0]["before"]}
    save("native", {"beforeCommit": args.before, "fixtureSHA256": sha256(original).hexdigest(),
                    "environment": {"macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                                    "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()},
                    "conditions": "Never-ordered AppKit window, optimized Swift, actual Markdown bridge; the same 300 ms wait covers reflow",
                    "pairs": pairs, "pairedMedianChange": differences})
    print(json.dumps(differences, indent=2), flush=True)


if __name__ == "__main__":
    main()
