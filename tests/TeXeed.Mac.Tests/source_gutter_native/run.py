#!/usr/bin/env python3
"""Inspect native source text and ruler geometry in an offscreen AppKit window."""

import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/source-gutter/native", type=Path)
    parser.add_argument("--baseline", default="a867601")
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--verify", action="store_true", help="Assert the native Windows geometry and painted ink with Sarasa SC installed")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    candidate = build(ROOT, run / "candidate", "Probe.swift")

    def sample(binary, directory, mode):
        directory.mkdir()
        home = directory / "home"
        home.mkdir()
        env = dict(os.environ, TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
                   TEXEED_HOME=str(directory / "state"), CFFIXED_USER_HOME=str(home))
        result = subprocess.run([binary, directory, mode], env=env, text=True, stdout=subprocess.PIPE, timeout=25)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        return result.stdout

    mode = "--verify" if args.verify else "--geometry"
    (run / "geometry.jsonl").write_text(sample(candidate, run / "geometry", mode), encoding="utf-8")
    if args.measure:
        previous = run / "previous"
        previous.mkdir()
        archive = subprocess.check_output(["git", "archive", args.baseline, "src/TeXeed.Mac/Sources/TeXeedMac"], cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        baseline = build(previous, run / "baseline", "Probe.swift")
        pairs = []
        versions = [("baseline", baseline), ("candidate", candidate)]
        for index in range(args.measure + 1):
            pair = {}
            for name, binary in versions[::(-1 if index % 2 else 1)]:
                pair[name] = json.loads(sample(binary, run / f"{index:02}-{name}", "--measure"))
            if index:
                pairs.append(pair)
        (run / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
