#!/usr/bin/env python3
"""Exercise two-button panning in the native PDF preview."""
import argparse
import json
from pathlib import Path
import sys
import runpy
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE


def build(directory, revision=None):
    root = ROOT
    if revision is not None:
        root = directory / "snapshot"
        root.mkdir(parents=True)
        archive = subprocess.check_output(mac_history.archive(revision, SOURCE), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    return BUILD(root, directory / "probe", "Probe.swift", ("-O", "-j", "5"), foreground=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/pdf-reading-drag")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--before")
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    if args.pairs and not (args.before or args.baseline_binary):
        parser.error("--pairs needs --before or --baseline-binary")

    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="drag-", dir=args.output.resolve()))
    print(directory, flush=True)
    fixture = directory / "vector-pages.pdf"
    candidate = args.binary or build(directory / "current")

    def run(binary, name, baseline=False):
        result = subprocess.run([binary.resolve(), fixture, *(["--baseline"] if baseline else [])],
                                text=True, capture_output=True, timeout=30)
        (directory / f"{name}.stderr").write_text(result.stderr)
        if result.returncode:
            print(result.stderr, end="", flush=True)
        result.check_returncode()
        return json.loads(result.stdout)

    functional = run(candidate, "functional")
    (directory / "functional.json").write_text(json.dumps(functional, indent=2) + "\n")
    if args.pairs:
        before = args.baseline_binary or build(directory / "before", args.before)
        variants = [("before", before), ("candidate", candidate)]
        pairs = []
        for i in range(args.pairs + 1):
            pair = {name: run(binary, f"{i}-{name}", name == "before")
                    for name, binary in variants[::(1 if i % 2 == 0 else -1)]}
            if i:
                pairs.append(pair)
        keys = ("dispatchMilliseconds", "settledMilliseconds", "netLiveHeapBytes", "visibleControls")
        differences = {key: median(pair["candidate"][key] - pair["before"][key] for pair in pairs) for key in keys}
        (directory / "pairs.json").write_text(json.dumps({"before": args.before, "medianPairedDifference": differences,
                                                          "pairs": pairs}, indent=2) + "\n")
        print(differences)
    print("PASS native PDF panning, release order, viewport follow and visible vector content")


if __name__ == "__main__":
    main()
