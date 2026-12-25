#!/usr/bin/env python3
"""Verify hidden AppKit reading geometry and compare the same fixture across builds."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sys
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
PROBE = HERE / "Probe.swift"


def compile_probe(source, executable):
    files = sorted(path for path in source.glob("*.swift") if path.name not in {"AppDelegate.swift", "main.swift"})
    with executable.with_suffix(".compile.log").open("w") as log:
        subprocess.run(["swiftc", "-swift-version", "5", "-O", "-j", "4", "-parse-as-library",
                        *map(str, files), str(PROBE), "-o", str(executable)],
                       stdout=log, stderr=log, cwd=REPO, check=True)


def run(executable, *options):
    return json.loads(subprocess.check_output([executable, *options], text=True, timeout=15))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline", default="a393dcc")
    parser.add_argument("--baseline-binary", type=Path, help="Reuse a compiled baseline with this measurement probe")
    parser.add_argument("--pairs", type=int, default=5)
    parser.add_argument("--diagnose-paint", action="store_true", help="Also measure identical layouts without drawing")
    args = parser.parse_args()
    if args.pairs < 0:
        parser.error("--pairs cannot be negative")
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="reading-lanes-"))
    print("Evidence:", output, flush=True)
    candidate = output / "candidate"
    if args.pairs and args.baseline_binary:
        baseline = args.baseline_binary.resolve(strict=True)
        compile_probe(REPO / SOURCE, candidate)
    elif args.pairs:
        previous = output / "previous"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, SOURCE), cwd=REPO)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        baseline = output / "baseline"
        with ThreadPoolExecutor(2) as pool:
            builds = [pool.submit(compile_probe, source, target) for source, target in
                      ((previous / SOURCE, baseline), (REPO / SOURCE, candidate))]
            for build in builds:
                build.result()
    else:
        compile_probe(REPO / SOURCE, candidate)
    geometry = run(candidate)
    (output / "native.json").write_text(json.dumps(geometry, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(geometry), flush=True)
    if not args.pairs:
        return

    variants = [("baseline", baseline), ("candidate", candidate)]
    modes = [("performance", [])]
    if args.diagnose_paint:
        modes.append(("without-paint", ["--without-paint"]))
    for mode, options in modes:
        samples = []
        for pair in range(args.pairs + 1):
            for name, executable in variants if pair % 2 == 0 else reversed(variants):
                measurements = run(executable, "--measure", *options)
                if pair:
                    samples.extend({"pair": pair, "variant": name, **row} for row in measurements)
        metrics = ("initialMilliseconds", "settledMilliseconds", "visibleControls", "heapDeltaBytes")
        groups = {f"{width}/{name}": {
            metric: median(s[metric] for s in samples if s["paneWidth"] == width and s["variant"] == name)
            for metric in metrics} for width in (620, 430) for name, _ in variants}
        result = {"baselineCommit": args.baseline, "geometry": geometry, "medians": groups, "samples": samples}
        (output / f"{mode}.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        print(json.dumps({mode: groups}), flush=True)


if __name__ == "__main__":
    main()
