#!/usr/bin/env python3
"""Compare the WPF assessment fixture in hidden AppKit exercise controls."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = ROOT / "tests/performance-fixtures/ai-practice-grade-mark/windows-exercise.json"


def build(folder, revision=None):
    folder.mkdir()
    source = ROOT / SOURCE
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCE)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", folder], input=archive, check=True)
        source = folder / SOURCE
    binary = folder / "probe"
    files = sorted(x for x in source.glob("*.swift") if x.name not in ("AppDelegate.swift", "main.swift"))
    log = folder / "compile.log"
    with log.open("w", encoding="utf-8") as output:
        result = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-j", "4", "-parse-as-library",
                                 *files, HERE / "Probe.swift", "-o", binary], stdout=output, stderr=output, timeout=210)
    if result.returncode:
        print(log.read_text(), flush=True)
        result.check_returncode()
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", help="Optional baseline Git revision for seven paired samples")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-grade-mark")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        candidate_build = pool.submit(build, run / "candidate")
        baseline_build = pool.submit(build, run / "baseline", args.before) if args.before else None
        candidate = candidate_build.result()
        baseline = baseline_build.result() if baseline_build else None

    def replay(binary, name, historical=False):
        folder = run / name
        home = folder / "home"
        home.mkdir(parents=True)
        environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"))
        args = [binary, FIXTURE, *(["--historical"] if historical else [])]
        result = subprocess.run(args, env=environment, text=True, capture_output=True, timeout=25)
        (folder / "probe.log").write_text(result.stdout + result.stderr, encoding="utf-8")
        if result.returncode:
            print(result.stderr, flush=True)
            result.check_returncode()
        return json.loads(result.stdout)

    def save(name, values):
        (run / (name + ".json")).write_text(json.dumps(values, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    save("functional", replay(candidate, "functional"))
    print("PASS native inline grade, tooltip, field help and height", flush=True)
    if not baseline:
        return
    save("baseline-functional", replay(baseline, "baseline-functional", historical=True))
    pairs = []
    for index in range(args.pairs + 1):
        order = [("before", baseline), ("candidate", candidate)]
        if index % 2:
            order.reverse()
        row = {key: replay(binary, f"{index:02}-{key}", historical=key == "before") for key, binary in order}
        if index:
            pairs.append(row)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    keys = ("dispatchMS", "settledMS", "liveBytesChanged", "visibleControls")
    changes = {key: median(pair["candidate"][key] - pair["before"][key] for pair in pairs) for key in keys}
    save("native", {"beforeCommit": args.before, "fixtureSHA256": sha256(FIXTURE.read_bytes()).hexdigest(),
                    "environment": {"macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                                    "CPU": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()},
                    "conditions": "Hidden AppKit window, actual AI Workspace form row, same assessment model. Optimized Swift builds. Settled waits 60 ms for layout.",
                    "pairs": pairs, "pairedMedianChange": changes})
    print(json.dumps(changes, indent=2), flush=True)


if __name__ == "__main__":
    main()
