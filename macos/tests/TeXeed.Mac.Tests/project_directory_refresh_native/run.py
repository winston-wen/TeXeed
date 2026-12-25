#!/usr/bin/env python3
"""Observe hidden files and actual external directory events in the native project sidebar."""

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
FIXTURE = ROOT / "tests/performance-fixtures/project-directory-refresh/files.json"


def run(probe, bridge, folder, *, expected, measure=False):
    folder.mkdir(parents=True, exist_ok=True)
    root, home = folder / "project", folder / "home"
    home.mkdir()
    fixture = json.loads(FIXTURE.read_text())
    for name, text in fixture["files"].items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode())
    if measure:
        (root / "watched/content.txt").write_bytes(b"CONTENT BEFORE\n")
    before = {name: (root / name).stat().st_mtime_ns for name in fixture["files"]}
    env = dict(os.environ, TEXEED_HOME=str(folder / "core"), CFFIXED_USER_HOME=str(home),
               TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    flags = (["--expect-refresh"] if expected else []) + (["--measure"] if measure else [])
    result = subprocess.run([probe.resolve(), root / "main.tex", FIXTURE, *flags], env=env, text=True,
                            capture_output=True, timeout=35)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    facts = json.loads(result.stdout)
    for name, content in fixture["files"].items():
        assert (root / name).read_bytes() == content.encode() and (root / name).stat().st_mtime_ns == before[name]
    facts.update(originalBytesAndMtimePreserved=True, fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest())
    return facts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--before")
    parser.add_argument("--before-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--expect-refresh", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-project-directory-refresh")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="directory-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O", "-j", "4")
    baseline = args.before_probe
    with ThreadPoolExecutor(max_workers=2) as pool:
        candidate_build = None if args.probe else pool.submit(build, ROOT, folder / "probe", "Probe.swift", flags, foreground=False)
        if args.before and not baseline:
            previous = folder / "previous"
            previous.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.before, "src/TeXeed.Mac"), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
            baseline_build = pool.submit(build, previous, folder / "baseline", "Probe.swift", flags, foreground=False)
            baseline = baseline_build.result()
        candidate = args.probe or candidate_build.result()

    expected = args.expect_refresh or baseline is not None
    facts = run(candidate, args.bridge, folder, expected=expected)
    (folder / "functional.json").write_text(json.dumps(facts, ensure_ascii=False, indent=2) + "\n")
    print("PASS native project directory refresh" if expected else "REPRODUCED hidden rows and stale external create/delete in B62", flush=True)
    if not baseline:
        return
    pairs = []
    variants = [("before", baseline), ("candidate", candidate)]
    for index in range(args.pairs + 1):
        pair = {name: run(binary, args.bridge, folder / f"pair-{index:02}-{name}", expected=name == "candidate", measure=True)
                for name, binary in variants[::(-1 if index % 2 else 1)]}
        if index:
            pairs.append(pair)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    stages = {stage: {key: median(pair["candidate"][stage][key] - pair["before"][stage][key] for pair in pairs)
                      for key in pairs[0]["before"][stage]} for stage in ("open", "externalCreate", "contentOnly")}
    sample = dict(before=args.before, macOS=platform.mac_ver()[0], architecture=platform.machine(),
                  fixtureSHA256=facts["fixtureSHA256"], pairs=pairs, pairedMedians=stages)
    (folder / "native.json").write_text(json.dumps(sample, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(stages, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
