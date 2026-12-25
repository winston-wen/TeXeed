#!/usr/bin/env python3
"""Verify scope-specific deletion, keyboard confirmation, and comment preservation."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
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


def build(folder, revision):
    folder.mkdir()
    source = ROOT / SOURCE
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCE)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", folder], input=archive, check=True)
        source = folder / SOURCE
    binary = folder / "probe"
    files = [file for file in sorted(source.glob("*.swift")) if file.name not in ("AppDelegate.swift", "main.swift")]
    log = folder / "compile.log"
    with log.open("w", encoding="utf-8") as output:
        result = subprocess.run(["swiftc", "-O", "-j", "4", "-swift-version", "5", "-parse-as-library", *files,
                                 HERE / "DeleteProbe.swift", "-o", binary], stdout=output, stderr=output, timeout=180)
    if result.returncode:
        print(log.read_text(), flush=True)
        result.check_returncode()
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline")
    parser.add_argument("--reuse-probes", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-annotation-delete")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(output, flush=True)
    if args.reuse_probes:
        candidate = args.reuse_probes / "candidate/probe"
        baseline = args.reuse_probes / "before/probe" if args.baseline else None
    else:
        with ThreadPoolExecutor(max_workers=2) as pool:
            current = pool.submit(build, output / "candidate", None)
            previous = pool.submit(build, output / "before", args.baseline) if args.baseline else None
            candidate = current.result()
            baseline = previous.result() if previous else None
    variants = [("before", baseline), ("candidate", candidate)] if baseline else [("candidate", candidate)]

    def sample(key, binary, name, measure=False):
        flags = (["--before"] if key == "before" else []) + (["--measure"] if measure else [])
        trial = subprocess.run([binary, *flags], text=True, capture_output=True, timeout=15)
        (output / (name + "-" + key + ".log")).write_text(trial.stdout + trial.stderr, encoding="utf-8")
        if trial.returncode:
            print(trial.stderr, flush=True)
            trial.check_returncode()
        return json.loads(trial.stdout)

    functional = {key: sample(key, binary, "functional") for key, binary in variants}
    print("PASS native annotation deletion by origin, edit cancellation, keyboard and completion", flush=True)
    if baseline:
        assert functional["before"]["slowClicksDeleted"] == [1, 1] and functional["before"]["deletedAfterEdit"] == 1
    keys = ("dispatchMS", "settledMS", "liveBytesChanged", "visibleControls")
    pairs = []
    for index in range(args.pairs + 1) if baseline else ():
        pair = {}
        for key, binary in variants[::(-1 if index % 2 else 1)]:
            value = sample(key, binary, f"sample-{index}", measure=True)
            pair[key] = {metric: value[metric] for metric in keys}
        if index:
            pairs.append(pair)
    differences = {metric: median(pair["candidate"][metric] - pair["before"][metric] for pair in pairs) for metric in keys} if pairs else {}
    result = {"beforeRevision": args.baseline, "macOS": platform.mac_ver()[0], "architecture": platform.machine(),
              "functional": functional, "pairs": pairs, "pairedMedianChange": differences}
    (output / "evidence.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(differences), flush=True)


if __name__ == "__main__":
    main()
