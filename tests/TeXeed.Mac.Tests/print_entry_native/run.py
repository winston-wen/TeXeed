#!/usr/bin/env python3
"""Replay advanced-print entry from the real TeXeed workspace."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def compile_probe(sources, destination):
    source_dir = destination.parent / (destination.name + "-source")
    source_dir.mkdir()
    for source in sources.glob("*.swift"):
        target = source_dir / source.name
        if source.name == "AppDelegate.swift":
            contents = source.read_text()
            start = contents.index("@main struct TeXeedMain")
            stop = contents.index("@MainActor final class AppDelegate")
            target.write_text(contents[:start] + contents[stop:])
        else:
            shutil.copy2(source, target)
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *sorted(source_dir.glob("*.swift")),
                    HERE / "Probe.swift", "-o", destination], check=True, timeout=180)


def run_trial(binary, root, fixture, bridge, flags):
    root.mkdir()
    project = root / "PrintableProject"
    project.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nPrinting from page two.\n\\end{document}\n")
    shutil.copy2(fixture, project / "main.pdf")
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(root / "core"), TEXEED_MAC_BRIDGE=str(bridge))
    result = subprocess.run([binary, "--probe", project, *flags], env=env, capture_output=True, text=True, timeout=90)
    (root / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stdout + result.stderr, end="")
        result.check_returncode()
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    comparison = parser.add_mutually_exclusive_group()
    comparison.add_argument("--before-sources", type=Path)
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--second-fixture", type=Path, help="Replay the second two-page comparison PDF with --controls")
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-print-entry")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--controls", action="store_true", help="Replay modal settings, page field and custom scale interactions")
    comparison.add_argument("--compare-settings", metavar="REVISION", help="Interleave the Page Setup benchmark with a current-UI source revision")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="entry-"))
    print(f"Evidence: {run}", flush=True)
    binaries = []
    if args.compare_settings:
        source_snapshot = run / "baseline-source"
        source_snapshot.mkdir()
        source_path = "src/TeXeed.Mac/Sources/TeXeedMac"
        archive = subprocess.check_output(["git", "archive", args.compare_settings, source_path], cwd=REPO)
        subprocess.run(["tar", "-x", "-C", source_snapshot], input=archive, check=True)
        before = run / "before"
        compile_probe(source_snapshot / source_path, before)
        binaries.append((before, ["--measure-settings"]))
    elif args.before_sources:
        before = run / "before"
        compile_probe(args.before_sources, before)
        binaries.append((before, ["--baseline"]))
    candidate = run / "candidate"
    compile_probe(args.sources, candidate)
    flags = ["--controls"] if args.controls else []
    if args.second_fixture:
        flags.extend(["--second-fixture", str(args.second_fixture.resolve())])
    if args.compare_settings:
        flags.append("--measure-settings")
    binaries.append((candidate, flags))

    observations = {
        "beforeRevision": args.compare_settings or "3daf8d1",
        "fixtureSHA256": hashlib.sha256(args.fixture.read_bytes()).hexdigest(),
        "bridgeSHA256": hashlib.sha256(args.bridge.read_bytes()).hexdigest(),
        "scenario": "Same mixed size PDF as Windows, reader page 2 zoom 180%. "
                    "Real File menu action and native AppKit key equivalents. "
                    "Measure through first raster. Net live native malloc delta and visible NSControls.",
        "before": [], "candidate": [],
    }
    if args.compare_settings:
        observations["scenario"] += " Open and lay out Page Setup, then cancel without printing."
        observations["warmupPairs"] = 1
    if args.second_fixture:
        observations["secondFixtureSHA256"] = hashlib.sha256(args.second_fixture.read_bytes()).hexdigest()
    for index in range(args.samples):
        for binary, flags in (binaries if index % 2 == 0 else reversed(binaries)):
            sample = run_trial(binary, run / f"{binary.name}-{index + 1}", args.fixture, args.bridge.resolve(), flags)
            observations[binary.name].append(sample)
    (run / "native.json").write_text(json.dumps(observations, indent=2, ensure_ascii=False) + "\n")
    print("PASS real File → Print and preview, Command+P, Command+Shift+P, detail view and live PDF viewport")


if __name__ == "__main__":
    main()
