#!/usr/bin/env python3
"""Check native independent PDF overlays and compare paired AppKit performance."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT_SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE_HASHES = (
    "58ec2d87aa28ad7c0e83dc737114041f87b8f3b3787d6584feac8d9868029337",
    "ccdbfcb8a9c083e25a25e02e9ac8437523986aa6a348044cd6c8470ecbf8cd46",
)
METRICS = ("dispatchMs", "settledMs", "heapBytes", "visibleControls")
PHASES = ("fit", "manual", "tiled", "resized", "refit")


def build(source, work):
    work.mkdir()
    files = sorted(str(path) for path in source.glob("*.swift") if path.name != "AppDelegate.swift")
    binary = work / "probe"
    subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(work / "modules"), *files, HERE / "Probe.swift",
                    "-o", binary], check=True)
    return binary


def capture(binary, work, label, fixture, *flags):
    environment = dict(os.environ, TEXEED_HOME=str(work / "core"))
    proc = subprocess.run([binary, fixture, *flags], env=environment,
                          text=True, capture_output=True, timeout=28)
    (work / (label + ".stderr")).write_text(proc.stderr)
    if proc.returncode:
        print(proc.stdout + proc.stderr, flush=True)
        proc.check_returncode()
    (work / (label + ".json")).write_text(proc.stdout)
    return json.loads(proc.stdout)


def comparison(rows):
    return {phase: {metric: [statistics.median(pair[variant]["phases"][phase][metric]
                                               for pair in rows)
                             for variant in ("baseline", "candidate")]
                    for metric in METRICS}
            for phase in PHASES}


def median_differences(rows):
    return {phase: {metric: statistics.median(pair["candidate"]["phases"][phase][metric]
                                              - pair["baseline"]["phases"][phase][metric]
                                              for pair in rows)
                    for metric in METRICS}
            for phase in PHASES}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--candidate-source", type=Path, default=ROOT / SWIFT_SOURCES)
    parser.add_argument("--before", help="Git commit for the paired baseline")
    parser.add_argument("--existing", type=Path, help="Reuse a previous evidence folder's built probes")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--pairs", type=int, default=7)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--functional-only", action="store_true")
    mode.add_argument("--paired-only", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="pdf-scroller-corner-", dir=args.output.resolve()))
    print(f"Evidence: {work}", flush=True)
    fixture = args.fixtures.resolve() / "body-footer-60.pdf"
    for path, expected in zip((fixture, fixture.with_suffix(".texeed-layout")), FIXTURE_HASHES):
        if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            raise ValueError(f"{path} is not the matched Windows fixture")

    sources = {"candidate": args.candidate_source.resolve()}
    if args.before and not args.existing:
        archive = subprocess.check_output(mac_history.archive(args.before, SWIFT_SOURCES), cwd=ROOT)
        checkout = work / "baseline-sources"
        checkout.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", checkout], input=archive, check=True)
        sources["baseline"] = checkout / SWIFT_SOURCES
    if args.existing:
        variants = ["baseline", "candidate"] if args.before else ["candidate"]
        binaries = {variant: args.existing.resolve() / variant / "probe" for variant in variants}
    else:
        with ThreadPoolExecutor(max_workers=len(sources)) as pool:
            tasks = {variant: pool.submit(build, source, work / variant)
                     for variant, source in sources.items()}
            binaries = {variant: task.result() for variant, task in tasks.items()}
    if args.build_only:
        return

    if not args.paired_only:
        for label, flags in (("overlay-cropped", ("crop",)),
                             ("legacy-cropped", ("legacy", "crop")), ("overlay-bare", ())):
            capture(binaries["candidate"], work, label, fixture, *flags)
            print(f"PASS corner controls: {label}", flush=True)
    if args.before and not args.functional_only:
        rows = []
        for index in range(args.pairs + 1):
            order = ("baseline", "candidate") if index % 2 else ("candidate", "baseline")
            rows.append({
                variant: capture(binaries[variant], work, f"{index}-{variant}", fixture, "crop",
                                 "--measure", *(["--baseline"] if variant == "baseline" else []))
                for variant in order
            })
            print(f"PASS corner pair {index} ({'warmup' if index == 0 else 'measured'})", flush=True)
        data = {"fixtureSHA256": FIXTURE_HASHES, "baseline": args.before,
                "fieldOrder": ("baseline", "candidate"),
                "medians": comparison(rows[1:]), "pairedMedianDeltas": median_differences(rows[1:]),
                "warmup": rows[0], "pairs": rows[1:]}
        (work / "paired.json").write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    main()
