#!/usr/bin/env python3
"""Replay poster preview and export from the Windows three-page color fixture."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FILES = ("PDFPrintPlan.swift", "PDFPrintDocument.swift")


def compile_probe(run, label, revision=None):
    sources = REPO / SOURCES
    if revision:
        sources = run / "before-sources"
        sources.mkdir()
        for name in FILES:
            data = subprocess.check_output(["git", "show", f"{revision}:{SOURCES / name}"], cwd=REPO)
            (sources / name).write_bytes(data)
    binary = run / label
    subprocess.run(["swiftc", "-O", "-j", "2", "-swift-version", "5", "-parse-as-library",
                    *(sources / name for name in FILES), HERE / "Probe.swift", "-o", binary],
                   check=True, timeout=60)
    return binary


def measure(binary, fixture, folder):
    flags = ["--before"] if binary.name == "before" else []
    raw = subprocess.check_output([binary, fixture, folder, *flags], timeout=40)
    result = json.loads(raw)
    (folder / "result.json").write_bytes(raw)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--compare", metavar="REVISION")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-print-guides")
    args = parser.parse_args()
    fixture = args.fixture.resolve()
    digest = hashlib.sha256(fixture.read_bytes()).hexdigest()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="guides-"))
    print(f"Evidence: {run}", flush=True)
    binaries = [compile_probe(run, "before", args.compare)] if args.compare else []
    binaries.append(compile_probe(run, "candidate"))
    observations = {
        "baseline": args.compare,
        "fixtureSHA256": digest,
        "conditions": {
            "pageAndLayout": "Page 1, first poster face, A4 with 18 pt printable inset, 180% scale and 5 mm overlap.",
            "sample": "Optimized production renderer, first 110 dpi preview and first 150 dpi export per color mode. "
                      "Validate rendered gray coordinates and rasterize the actual 150 dpi output PDF.",
            "allocations": "Process net live malloc bytes during each measured render or PDF write.",
            "nativeControlsChanged": 0,
            "physicalJobs": 0,
        },
        "warmup": 1,
        "before": [],
        "candidate": [],
    }
    for binary in binaries:
        measure(binary, fixture, run / f"{binary.name}-warmup")
    for index in range(args.samples):
        for binary in binaries if index % 2 == 0 else reversed(binaries):
            sample = measure(binary, fixture, run / f"{binary.name}-{index + 1}")
            observations[binary.name].append(sample)
    for before, after in zip(observations["before"], observations["candidate"]):
        for key in ("previewsWithoutGuidesSHA256", "exportsWithoutGuidesSHA256"):
            assert before[key] == after[key], "The colors or geometry of the PDF content changed"
    assert hashlib.sha256(fixture.read_bytes()).hexdigest() == digest, "The print source was modified"
    (run / "native.json").write_text(json.dumps(observations, indent=2) + "\n")
    print("PASS the preview and exported PDF keep poster guides in all three color modes")


if __name__ == "__main__":
    main()
