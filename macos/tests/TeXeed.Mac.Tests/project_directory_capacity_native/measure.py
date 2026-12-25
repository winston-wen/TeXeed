#!/usr/bin/env python3
"""Pair the normal B65 and candidate AppKit catalogue on the same 2,400 files."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import sys
import platform
import runpy
from statistics import median
import subprocess
import tempfile

from run import HERE, ROOT, prepare_fixture

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


def sample(probe, bridge, folder, *, complete):
    folder.mkdir()
    main, manifest, home = prepare_fixture(folder)
    env = dict(os.environ, TEXEED_HOME=str(folder / "core"), CFFIXED_USER_HOME=str(home),
               TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    flags = ["--expect-complete"] if complete else []
    result = subprocess.run([probe.resolve(), main, manifest, "--measure", *flags], env=env,
                            text=True, capture_output=True, timeout=45)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    return json.loads(result.stdout)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--before", default="d0634d2")
    parser.add_argument("--before-probe", type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-project-directory-capacity")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="paired-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O", "-j", "4")
    baseline, candidate = args.before_probe, args.probe
    with ThreadPoolExecutor(max_workers=2) as pool:
        if not baseline:
            previous = folder / "previous"
            previous.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.before, "src/TeXeed.Mac"), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
            comparison = pool.submit(build, previous, folder / "baseline", "Probe.swift", flags, foreground=False)
        if not candidate:
            newer = pool.submit(build, ROOT, folder / "candidate", "Probe.swift", flags, foreground=False)
        baseline = baseline or comparison.result()
        candidate = candidate or newer.result()
    variants = [("before", baseline), ("candidate", candidate)]
    pairs = []
    for i in range(args.pairs + 1):
        pair = {name: sample(probe, args.bridge, folder / f"pair-{i:02}-{name}", complete=name == "candidate")
                for name, probe in variants[::(-1 if i % 2 else 1)]}
        if i:
            pairs.append(pair)
        print(f"Paired run {i}/{args.pairs}", flush=True)
    keys = pairs[0]["before"]["performance"].keys()
    medians = {key: median(pair["candidate"]["performance"][key] - pair["before"]["performance"][key] for pair in pairs)
               for key in keys}
    data = dict(baseline=args.before, macOS=platform.mac_ver()[0], architecture=platform.machine(), pairs=pairs, pairedMedians=medians)
    (folder / "native.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(medians), flush=True)
