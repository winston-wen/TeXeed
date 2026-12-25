"""Compare the native rich-answer fixture on two self-contained Mac app bundles."""
import argparse
import json
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HARNESS = ROOT / "tests/TeXeed.Mac.Tests/ai_rich_native/run.py"
SWIFT_SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
METRIC = re.compile(r"firstText=([\d.]+)ms complete=([\d.]+)ms heapDelta=(-?\d+)B controls=(\d+)")


def run(arguments: list[str], output: Path) -> tuple[dict, Path]:
    result = subprocess.run([sys.executable, HARNESS, "--first-render-only", "--output", output, *arguments],
                            capture_output=True, text=True, timeout=150)
    match = METRIC.search(result.stdout)
    evidence = re.search(r"^Evidence: (.+)$", result.stdout, re.MULTILINE)
    if result.returncode or match is None or evidence is None:
        raise RuntimeError(result.stdout + result.stderr)
    first, complete, heap, controls = match.groups()
    sample = {"firstTextMs": float(first), "completedMs": float(complete),
              "liveHeapDeltaBytes": int(heap), "visibleControls": int(controls)}
    binary = Path(evidence.group(1)) / "TeXeedRichProbe.app/Contents/MacOS/TeXeedRichProbe"
    return sample, binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous-app", type=Path, required=True)
    parser.add_argument("--app", type=Path, default=ROOT / "artifacts/macos/TeXeed.app")
    parser.add_argument("--previous-commit", default="2a092ed")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="texeed-rich-measurement-") as temporary:
        workspace = Path(temporary)
        archive = subprocess.check_output(["git", "archive", args.previous_commit, SWIFT_SOURCE], cwd=ROOT)
        subprocess.run(["tar", "-xC", workspace], input=archive, check=True)
        _, old_binary = run(["--app", str(args.previous_app), "--source-dir", str(workspace / SWIFT_SOURCE), "--expect-plain"], workspace)
        _, new_binary = run(["--app", str(args.app)], workspace)
        options = {
            "old": ["--app", str(args.previous_app), "--probe-binary", str(old_binary), "--expect-plain"],
            "new": ["--app", str(args.app), "--probe-binary", str(new_binary)],
        }
        samples = {"old": [], "new": []}
        for index in range(args.samples):
            for group in (("old", "new") if index % 2 == 0 else ("new", "old")):
                sample, _ = run(options[group], workspace)
                samples[group].append(sample)
    medians = {group: {metric: statistics.median(values[metric] for values in rows) for metric in rows[0]}
               for group, rows in samples.items()}
    result = {"baseline": args.previous_commit,
              "method": "Same AppKit fixture and loopback Responses. Each child uses an isolated cold project and TeX cache. 75 ms observation polling. Swift debug harness, self-contained release bridges.",
              "environment": {"os": platform.mac_ver()[0], "architecture": platform.machine(),
                              "swift": subprocess.check_output(["swiftc", "--version"], text=True).strip(),
                              "trackedHeap": "Default malloc zone live net, excluding cumulative, bridge and TeX subprocess allocations."},
              "samples": samples, "medians": medians}
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
