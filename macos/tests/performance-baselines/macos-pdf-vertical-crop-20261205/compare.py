#!/usr/bin/env python3
"""Measure the same AppKit viewport and input with the matched Mac preview builds."""

import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import subprocess


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def write_binary(root: Path, binary: Path, candidate: bool) -> None:
    files = sorted(root.glob("*.swift"))
    sources = [str(file) for file in files if file.name != "AppDelegate.swift"]
    defines = ["-D", "CROP_COMPRESSION"] if candidate else []
    subprocess.run(["swiftc", "-O", "-swift-version", "5", "-parse-as-library", *defines,
                    *sources, str(HERE / "CropPerformanceProbe.swift"), "-o", str(binary)], check=True)


def sample(executable: Path, fixture: Path, mode: str, bridge: Path) -> list:
    result = subprocess.run([str(executable), str(fixture), mode], text=True, capture_output=True,
                            env={**os.environ, "TEXEED_MAC_BRIDGE": str(bridge)}, timeout=25)
    if result.returncode != 0:
        raise RuntimeError(f"{executable.name} {mode}: {result.stderr}")
    return json.loads(result.stdout)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", type=Path, required=True, help="Swift sources for the historical Mac build")
    parser.add_argument("--before-bridge", type=Path, required=True)
    parser.add_argument("--after-bridge", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--count", type=int, default=5)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    before, after = (args.output.resolve() / name for name in ("Before", "After"))
    baseline = shutil.copytree(args.before.resolve(), args.output / "before-sources", dirs_exist_ok=True)
    candidate = shutil.copytree(REPO / "src/TeXeed.Mac/Sources/TeXeedMac", args.output / "after-sources", dirs_exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
        first = executor.submit(write_binary, baseline, before, False)
        second = executor.submit(write_binary, candidate, after, True)
        first.result()
        second.result()
    scenarios = [
        ("before-edge", before, "edge", args.before_bridge.resolve()),
        ("after-edge", after, "edge", args.after_bridge.resolve()),
        ("after-compressed", after, "compressed", args.after_bridge.resolve()),
    ]
    report = []
    for index in range(args.count + 1):
        result = {}
        order = scenarios if index % 2 == 0 else list(reversed(scenarios))
        for name, program, mode, bridge in order:
            result[name] = sample(program, args.fixture.resolve(), mode, bridge)
        if index > 0:
            report.append(result)
        print(f"Completed {'warm-up' if index == 0 else index}", flush=True)
    (args.output / "native.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
