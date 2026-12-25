#!/usr/bin/env python3
"""Compare native Welcome resizing across two WelcomeView source versions."""

import argparse
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--welcome", type=Path,
                        default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac/WelcomeView.swift")
    parser.add_argument("--before-welcome", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-window-minimum")
    parser.add_argument("--samples", type=int, default=7)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="measure-"))
    print("Evidence:", run, flush=True)
    binaries = {"before": run / "before", "candidate": run / "candidate"}
    for name, source in [("before", args.before_welcome), ("candidate", args.welcome)]:
        subprocess.run(["swiftc", "-O", "-swift-version", "5", "-parse-as-library",
                        source, HERE / "Benchmark.swift", "-o", binaries[name]], check=True, timeout=60)

    def sample(name):
        result = subprocess.run([binaries[name]], capture_output=True, text=True, check=True, timeout=20)
        return json.loads(result.stdout)

    for name in binaries:
        sample(name)
    pairs = []
    for number in range(args.samples):
        ordered = ("before", "candidate") if number % 2 == 0 else ("candidate", "before")
        pairs.append({name: sample(name) for name in ordered})

    changes = {}
    for step, values in pairs[0]["before"].items():
        changes[step] = {metric: median(pair["candidate"][step][metric] - pair["before"][step][metric] for pair in pairs)
                         for metric in values}
    (run / "native.json").write_text(json.dumps({"pairs": pairs, "pairedMedianChange": changes}, indent=2) + "\n")
    print(json.dumps(changes, indent=2))


if __name__ == "__main__":
    main()
