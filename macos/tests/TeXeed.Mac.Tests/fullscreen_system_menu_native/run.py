#!/usr/bin/env python3
"""Compare the original full-screen window menu with macOS menu routing."""

import argparse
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
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac/FullscreenMenu.swift")
INSTRUMENTATION = """
extension FullscreenMenu {
    func probeHandle(_ event: NSEvent) -> NSEvent? { handle(event) }
    var probeInstalled: Bool { eventMonitor != nil }
}
"""


def build(output, working, baseline):
    files = {
        "before": subprocess.check_output(["git", "show", mac_history.source(f"{baseline}:{SOURCE}")], cwd=ROOT, text=True),
        "after": (ROOT / SOURCE).read_text() + INSTRUMENTATION,
    }
    for version, content in files.items():
        source = working / f"{version}.swift"
        source.write_text(content)
        flags = ["-D", "LEGACY"] if version == "before" else []
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-parse-as-library", *flags,
                        "-module-cache-path", working / "module-cache", source, HERE / "Probe.swift",
                        "-o", output / version], check=True, timeout=150)


def measure(output):
    samples = []
    for number in range(8):
        order = ("before", "after") if number % 2 == 0 else ("after", "before")
        pair = {}
        for version in order:
            result = subprocess.run([output / version], capture_output=True, text=True, timeout=12)
            (output / f"{number:02}-{version}.log").write_text(result.stdout + result.stderr)
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
            pair[version] = {row["phase"]: row for row in map(json.loads, result.stdout.splitlines())}
        samples.append(pair)
    return samples


def summarize(samples):
    return {
        phase: {
            metric: {
                "before": median(pair["before"][phase][metric] for pair in samples),
                "after": median(pair["after"][phase][metric] for pair in samples),
                "medianPairedChange": median(pair["after"][phase][metric] - pair["before"][phase][metric] for pair in samples),
            }
            for metric in ("synchronousMS", "settledMS", "netHeapBytes", "visibleControls")
        }
        for phase in ("install", "hover")
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline", default="9be7bb53")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="texeed-system-menu-") as work:
        build(output, Path(work), args.baseline)
    warmup, *samples = measure(output)
    report = {"baseline": args.baseline, "system": platform.mac_ver()[0], "warmup": warmup,
              "samples": samples, "summary": summarize(samples)}
    (output / "paired.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report["summary"]))


if __name__ == "__main__":
    main()
