#!/usr/bin/env python3
"""Replay TeXeed pane divider gestures in offscreen AppKit windows."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SWIFT_SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def compile_probe(sources, output):
    swift = [file for file in sorted(sources.glob("*.swift")) if file.name != "AppDelegate.swift"]
    modern = "restoreBaseSplitLeftFraction" in (sources / "WorkspaceView.swift").read_text()
    flags = ["-D", "WORKSPACE_DIVIDER"] if modern else []
    subprocess.run(["swiftc", "-O", "-swift-version", "5", "-parse-as-library", *flags,
                    *swift, HERE / "Probe.swift", "-o", output], check=True, timeout=240)
    return modern


def record(binary, env, output):
    result = subprocess.run([binary, "1040"], capture_output=True, text=True, timeout=45, env=env)
    output.with_suffix(".log").write_text(result.stderr)
    result.check_returncode()
    return json.loads(result.stdout)[0]


def columns(snapshot):
    return [snapshot["sidebarWidth"] if snapshot["sidebarVisible"] else snapshot["editorLeft"],
            snapshot["sidebarLineWidth"], snapshot["editorWidth"], snapshot["centerLineWidth"],
            snapshot["previewWidth"]]


def near(actual, expected):
    assert len(actual) == len(expected) and all(abs(a - e) < 0.01 for a, e in zip(actual, expected)), (actual, expected)


def check(candidate):
    start = [294, 2, 380.513, 2, 361.487]
    near(columns(candidate["initial"]), start)
    for edge, dimension in [("sidebar", "sidebarWidth"), ("center", "editorWidth")]:
        group = candidate[edge]
        near(columns(group["sequence"]["before"]), start)
        for hit in group["hits"]:
            assert hit["hit"] == (abs(hit["pickup"]) <= 4), hit
            distance = 25 if hit["hit"] else 0
            near([hit["after"][dimension] - hit["before"][dimension]], [distance])
        for recorded in group["noMove"] + [group[key] for key in ("escape", "singleClick", "doubleClick")]:
            near(columns(recorded["after"]), start)
        floor = group["sequence"]["before"][dimension]
        near([step[dimension] - floor for step in group["sequence"]["steps"]], [0, 1, 5, 25, 0, -25])
        keyboard = group["keyboard"]
        assert keyboard["focused"]
        near([keyboard["right"][dimension] - keyboard["before"][dimension]], [10])
        near(columns(keyboard["left"]), start)

    near([step["editorWidth"] for step in candidate["windowsCenterPickup"]["steps"]],
         [360.513, 361.513, 365.513, 385.513, 360.513, 335.513])
    last = candidate["sidebarClampBacktracking"]
    near([step["sidebarWidth"] for step in last["steps"]], [242, 242, 242, 242, 243, 242])
    overrun = candidate["sidebarOverrun"]["steps"]
    near([step["gridWidth"] for step in overrun], [1326, 1516, 1726, 1516, 1326])
    for step in overrun:
        near(columns(step)[2:], [240, 2, 240])
    for key, expected in [
        ("centerLeftClampBacktracking", [240, 240, 240, 240, 241, 240]),
        ("centerRightClampBacktracking", [463, 463, 463, 463, 462, 463]),
    ]:
        near([step["editorWidth"] for step in candidate[key]["steps"]], expected)
    continuity = candidate["collapseRestore"]
    for key in ("expanded", "reopened", "reopenedPreview"):
        near(columns(continuity[key]), [333, 2, 431, 2, 272])
    near(columns(continuity["collapsed"]), [42, 0, 610.634, 2, 385.366])
    near(columns(continuity["closedPreview"]), [333, 2, 705, 0, 0])
    assert not continuity["closedPreview"]["centerGripVisible"]
    near(columns(candidate["reload"]["narrow"]), [333, 2, 240, 2, 240])
    near(columns(candidate["reload"]["restored"]), [333, 2, 431, 2, 272])


def compare(before, candidate):
    samples = {}
    for edge in ("sidebar", "center", "sidebarReleaseAway"):
        pair = []
        for previous, current in zip(before, candidate):
            a, b = (version["performance"][edge] for version in (previous, current))
            metrics = ("syncMS", "displayMS", "settledMS", "syncHeap", "liveHeap", "settledHeap", "visibleControls")
            pair.append({metric: [a[metric], b[metric]] for metric in metrics})
        samples[edge] = {
            "sameCenterPickupPlus25": pair,
            "pairedMedianChange": {metric: median(sample[metric][1] - sample[metric][0] for sample in pair)
                                   for metric in metrics},
        }
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sources", type=Path, default=REPO / SWIFT_SOURCES)
    parser.add_argument("--before-sources", type=Path)
    parser.add_argument("--project", type=Path, default=REPO.parent / "examples/ResearchNote")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-divider-native")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--app-dispatch", action="store_true", help="Dispatch mouse events through NSApplication")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)

    env = dict(os.environ)
    main_file = args.project.resolve() / "main.tex"
    pdf = args.project.resolve() / "main.pdf"
    env["TEXEED_DIVIDER_SOURCE"] = str(main_file)
    if args.app_dispatch:
        env["TEXEED_DIVIDER_APP_DISPATCH"] = "1"
    fixture = {"main.tex": sha256(main_file.read_bytes()).hexdigest()}
    if pdf.is_file():
        env["TEXEED_DIVIDER_PDF"] = str(pdf)
        fixture["main.pdf"] = sha256(pdf.read_bytes()).hexdigest()
    binaries = {}
    if args.before_sources:
        binaries["before"] = run / "before"
        compile_probe(args.before_sources, binaries["before"])
    binaries["candidate"] = run / "candidate"
    current = compile_probe(args.sources, binaries["candidate"])

    results = {name: [] for name in binaries}
    for name, binary in binaries.items():
        record(binary, env, run / (name + "-warmup.json"))
    for n in range(args.samples):
        ordered = list(binaries.items())
        if n % 2:
            ordered.reverse()
        for name, binary in ordered:
            dump = run / f"{name}-{n + 1}.json"
            sample = record(binary, env, dump)
            dump.write_text(json.dumps(sample, indent=2, ensure_ascii=False) + "\n")
            if current and name == "candidate":
                check(sample)
            results[name].append(sample)
    baseline = {"fixture": fixture, "samples": args.samples}
    if args.before_sources:
        baseline["performance"] = compare(results["before"], results["candidate"])
    (run / "native.json").write_text(json.dumps(baseline, indent=2) + "\n")
    print("PASS AppKit divider hit areas, pickup, clamps and restored pane widths")


if __name__ == "__main__":
    main()
