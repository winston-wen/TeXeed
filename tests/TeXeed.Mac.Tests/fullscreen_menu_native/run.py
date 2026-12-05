#!/usr/bin/env python3
"""Exercise the native full-screen menu event route in a private offscreen window."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def main():
    here = Path(__file__).resolve().parent
    repo = here.parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="9017907", help="Build 28 source commit")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    sources = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    args.output.mkdir(parents=True, exist_ok=True)
    samples = []
    with tempfile.TemporaryDirectory(prefix="texeed-fullscreen-menu-") as scratch:
        temp = Path(scratch)
        before_window = temp / "TeXeedWindow.swift"
        before_window.write_bytes(subprocess.check_output(
            ["git", "show", f"{args.baseline}:{sources / 'TeXeedWindow.swift'}"], cwd=repo))
        variants = {
            "baseline": [before_window],
            "candidate": ["-D", "CANDIDATE", *(repo / sources / name for name in
                           ("TeXeedWindow.swift", "FullscreenMenu.swift", "CaptionWindowMenu.swift", "ProjectWindowPlacement.swift"))],
        }
        for variant, files in variants.items():
            subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-parse-as-library", *files,
                            here / "Probe.swift", "-o", temp / variant], check=True)
        for index in range(args.pairs + 1):
            order = list(variants) if index % 2 == 0 else list(reversed(variants))
            row = {"pair": index, "warmup": index == 0}
            for variant in order:
                result = subprocess.run([temp / variant], capture_output=True, text=True, timeout=20)
                (args.output / f"{index:02d}-{variant}.log").write_text(result.stdout + result.stderr)
                print(f"{index:02d} {variant} exit {result.returncode}", flush=True)
                if result.returncode != 0:
                    raise RuntimeError(result.stdout + result.stderr)
                row[variant] = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
            samples.append(row)
    (args.output / "samples.json").write_text(json.dumps(samples, indent=2) + "\n")


if __name__ == "__main__":
    main()
