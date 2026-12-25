#!/usr/bin/env python3
"""Replay native PDF box selection autoscroll with the shared Windows fixture."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import platform
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE_HASH = "58ec2d87aa28ad7c0e83dc737114041f87b8f3b3787d6584feac8d9868029337"
METRICS = ("dispatchMilliseconds", "captureMillisecondsFromRelease", "netLiveMallocBytes")


def build(binary, revision=None):
    sources = REPO / SOURCE
    if revision:
        checkout = binary.parent / "baseline-source"
        checkout.mkdir()
        snapshot = subprocess.check_output(mac_history.archive(revision, SOURCE.as_posix()), cwd=REPO)
        subprocess.run(["tar", "-x", "-C", checkout], input=snapshot, check=True)
        sources = checkout / SOURCE
    swift = sorted(source for source in sources.glob("*.swift") if source.name != "AppDelegate.swift")
    log_path = binary.parent / f"{binary.name}-build.log"
    with log_path.open("w") as log:
        subprocess.run(["swiftc", "-O", "-j", "4", "-swift-version", "5", "-parse-as-library",
                        *swift, HERE / "Probe.swift", "-o", binary], check=True, stdout=log, stderr=log, timeout=210)


def trial(binary, fixture, output, bridge, *, baseline=False, formal=False, phase=False):
    flags = ["--phase"] if phase else []
    if baseline:
        flags.append("--legacy-phase" if phase else "--baseline")
    if formal:
        flags.append("--formal")
    env = dict(os.environ, TEXEED_MAC_BRIDGE=str(bridge), TEXEED_HOME=str(output.with_suffix(".core")))
    run = subprocess.run([binary, fixture, *flags], capture_output=True, text=True, timeout=35, env=env)
    output.write_text(run.stdout + run.stderr)
    if run.returncode:
        raise RuntimeError(f"{output.name} exited with {run.returncode}\n{run.stdout}{run.stderr}")
    return json.loads(run.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--phase", action="store_true", help="Compare timer activation while a valid selection moves through the center and the edge")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-pdf-selection-edge")
    args = parser.parse_args()
    if args.pairs < 0 or (args.pairs and not args.baseline):
        parser.error("paired measurement requires --baseline")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="selection-edge-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    fixtures = run / "fixtures"
    bridge = args.bridge.resolve(strict=True)
    subprocess.run(["python3", REPO / "tests/performance-fixtures/pdf-crop.py", fixtures], check=True, timeout=15)
    fixture = fixtures / "body-footer-60.pdf"
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != FIXTURE_HASH:
        raise RuntimeError("Unexpected shared fixture fingerprint")
    binaries = args.reuse_binaries or run
    versions = ["baseline", "candidate"] if args.baseline else ["candidate"]
    if not args.reuse_binaries:
        for version in versions:
            build(binaries / version, args.baseline if version == "baseline" else None)

    def run_trial(version, label, formal=False):
        return trial(binaries / version, fixture, run / f"{label}-{version}.log", bridge,
                     baseline=version == "baseline", formal=formal, phase=args.phase)

    results = {
        "fixtureSHA256": FIXTURE_HASH,
        "bridgeSHA256": hashlib.sha256(bridge.read_bytes()).hexdigest(),
        "baselineRevision": args.baseline,
        "macOS": platform.mac_ver()[0],
        "macOSBuild": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
        "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "scenario": "520 × 640 AppKit PDF viewport, 300% zoom, physical edge of page 20 positioned 80 points beyond the viewport. "
                    "Native pointer events are sent to the mounted preview's local event router in an unordered window. "
                    "Hold the pointer still at 28 and 20 points "
                    "from the bottom for 420 ms; release, use the preview's annotation menu action, validate original coordinate PNGs, "
                    "then wait 115 ms to check autoscroll has stopped. The positive control at 20 points scrolls in both builds.",
        "functional": {version: run_trial(version, "function") for version in versions},
    }
    if args.phase:
        results["scenario"] += " Also compare the first step after a valid central drag enters the edge band and after a short retreat and reentry."
    if args.pairs:
        for version in versions:
            run_trial(version, "warmup", formal=True)
        pairs = []
        for i in range(args.pairs):
            versions_in_order = versions if i % 2 == 0 else versions[::-1]
            pairs.append({version: run_trial(version, f"pair-{i + 1}", formal=True) for version in versions_in_order})
        results["warmupPairs"] = 1
        results["pairOrders"] = [versions if i % 2 == 0 else versions[::-1] for i in range(args.pairs)]
        results["pairs"] = pairs
        results["medians"] = {
            scenario: {
                name: {
                    metric: statistics.median(
                        sample[name][scenario][metric] if name != "pairedDelta"
                        else sample["candidate"][scenario][metric] - sample["baseline"][scenario][metric]
                        for sample in pairs)
                    for metric in (*METRICS, "visibleControlsAfter")
                }
                for name in (*versions, "pairedDelta")
            }
            for scenario in ("bottom28", "bottom20")
        }
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != FIXTURE_HASH:
        raise RuntimeError("The PDF selection changed the original fixture")
    (run / "observations.json").write_text(json.dumps(results, indent=2) + "\n")
    if args.pairs:
        print(json.dumps(results["medians"], indent=2))
    else:
        print("PASS native selection-edge checks on " + ", ".join(versions))


if __name__ == "__main__":
    main()
