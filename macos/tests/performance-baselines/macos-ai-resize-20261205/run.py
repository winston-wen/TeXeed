#!/usr/bin/env python3
"""Record paired native resize samples from one shared conversation fixture."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import re
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HARNESS = ROOT / "tests/TeXeed.Mac.Tests/ai_resize_native"
SWIFT_SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
ARTIFACTS = ROOT / "artifacts/macos-ai-resize/perf"


def run_probe(options, output, matched_widths):
    dimensions = ["--matched-reader-widths"] if matched_widths else ["--middle", "538"]
    result = subprocess.run(
        [sys.executable, HARNESS / "run.py", "--output", output, *dimensions, *options],
        cwd=ROOT, capture_output=True, text=True, timeout=240)
    evidence = re.search(r"^Evidence: (.+)$", result.stdout, re.MULTILINE)
    if result.returncode or evidence is None:
        raise RuntimeError(result.stdout + result.stderr)
    folder = Path(evidence.group(1))
    geometry = json.loads((folder / "geometry.json").read_text())
    binary = folder / "TeXeedResizeProbe.app/Contents/MacOS/TeXeedResizeProbe"
    return geometry, binary


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_sha256(folder):
    source = hashlib.sha256()
    for file in sorted(folder.glob("*.swift")):
        source.update(file.name.encode())
        source.update(b"\0")
        source.update(file.read_bytes())
    return source.hexdigest()


def fingerprint(app):
    contents = app / "Contents"
    plist = plistlib.loads((contents / "Info.plist").read_bytes())
    return {
        "version": plist["CFBundleShortVersionString"],
        "build": plist["CFBundleVersion"],
        "appSha256": sha256(contents / "MacOS/TeXeedMac"),
        "bridgeSha256": sha256(contents / "Resources/Runtime/TeXeed.Mac.Bridge.dll"),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous-app", type=Path, required=True)
    parser.add_argument("--app", type=Path, default=ROOT / "artifacts/macos/TeXeed.app")
    parser.add_argument("--source-dir", type=Path, default=ROOT / SWIFT_SOURCE)
    parser.add_argument("--previous-commit", default="0efe802")
    parser.add_argument("--samples", type=int, default=5)
    parser.add_argument("--matched-reader-widths", action="store_true", help="hold the effective reader widths fixed across builds")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")

    variants = {
        "baseline": {"app": args.previous_app.resolve(), "flags": ["--baseline"]},
        "candidate": {"app": args.app.resolve(), "flags": ["--measure", "--source-dir", args.source_dir.resolve()]},
    }
    samples = {label: [] for label in variants}
    geometry = {}
    ARTIFACTS.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="texeed-resize-baseline-") as temporary:
        archive = subprocess.check_output(["git", "archive", args.previous_commit, SWIFT_SOURCE], cwd=ROOT)
        subprocess.run(["tar", "-xC", temporary], input=archive, check=True)
        variants["baseline"]["flags"] += ["--source-dir", Path(temporary) / SWIFT_SOURCE]
        for label, settings in variants.items():
            first, binary = run_probe(["--app", settings["app"], *settings["flags"]], ARTIFACTS / label,
                                      args.matched_reader_widths)
            geometry[label] = [{key: value for key, value in step.items()
                                if key not in {"milliseconds", "synchronousMilliseconds", "netHeapBytes"}}
                               for step in first]
            source = binary.parents[3] / "source"
            settings["fingerprint"] = {
                **fingerprint(settings["app"]),
                "compiledSwiftSourcesSha256": source_sha256(source),
            }
            settings["measured"] = ["--app", settings["app"], "--probe-binary", binary,
                                    "--baseline" if label == "baseline" else "--measure"]
        for i in range(args.samples):
            order = list(variants)
            if i % 2:
                order.reverse()
            for label in order:
                measured, _ = run_probe(variants[label]["measured"], ARTIFACTS / label, args.matched_reader_widths)
                samples[label].append([{
                    key: value for key, value in step.items()
                    if key in {"milliseconds", "synchronousMilliseconds", "netHeapBytes", "visibleViews", "controls"}
                } for step in measured])

    result = {
        "baselineCommit": args.previous_commit,
        "fixtureSha256": sha256(HARNESS / "conversation.md"),
        "environment": {
            "macOS": platform.mac_ver()[0],
            "architecture": platform.machine(),
            "model": subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip(),
            "chip": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
            "swift": subprocess.check_output(["swiftc", "--version"], text=True).splitlines()[0],
            "appearance": "dark",
        },
        "method": {
            "probe": "AppKit window, fresh process and isolated project per sample, local Responses mock. The probe compiles TeXeed Swift sources; the app bundle supplies the bridge and packaged fonts.",
            "widths": "Fixed actual text layout widths 922, 510, 282, and 922 points; outer windows account for per-build text insets." if args.matched_reader_widths else "Fixed outer window widths 950, 538, 310, and 950 points.",
            "open": "ContinuousClock from opening the workspace through first complete formula/table layout; 35 ms predicate polling",
            "resize": "ContinuousClock before setContentSize through forced layout and two 18 ms delay/layout cycles; synchronousMilliseconds ends after initial forced layout",
            "netHeapBytes": "After-minus-before native process malloc_zone_statistics(NULL).size_in_use. Bridge child processes and individual allocation traffic are excluded.",
            "visibleViews": "NSViews with nonempty visibleRect and without hidden ancestors, including NSControls.",
            "sampleOrder": "Independent process pairs, alternating baseline/candidate and candidate/baseline after one warm-up of each.",
        },
        "probeSha256": sha256(HARNESS / "Probe.swift"),
        "builds": {name: settings["fingerprint"] for name, settings in variants.items()},
        "operationOrder": [step["operation"] for step in geometry["baseline"]],
        "windowGeometry": geometry,
        "samples": samples,
    }
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    for i, operation in enumerate(result["operationOrder"]):
        medians = {label: {
            key: statistics.median(sample[i][key] for sample in series) for key in series[0][i]
        } for label, series in samples.items()}
        print(operation, json.dumps(medians), flush=True)


if __name__ == "__main__":
    main()
