#!/usr/bin/env python3
"""Compare the native source find panel with the previous macOS release."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(root, variant, baseline):
    build_dir = root / variant
    build_dir.mkdir()
    swift_sources = build_dir / SOURCE
    if variant == "before":
        archive = subprocess.check_output(["git", "archive", baseline, str(SOURCE)], cwd=REPO)
        subprocess.run(["tar", "-x", "-C", build_dir], input=archive, check=True)
    else:
        shutil.copytree(REPO / SOURCE, swift_sources)
    sources = sorted(path for path in swift_sources.glob("*.swift") if path.name != "AppDelegate.swift")
    binary = build_dir / "probe"
    subprocess.run(["swiftc", "-O", "-swift-version", "5", "-parse-as-library", *sources,
                    HERE / "Probe.swift", "-o", binary], check=True, timeout=300)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--baseline", default="de6ca07")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/source-find-performance")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="replay-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    before = build(run, "before", args.baseline)
    after = build(run, "after", args.baseline)
    samples = {"before": [], "after": []}
    for number in range(8):
        for binary in ((before, after) if number % 2 == 0 else (after, before)):
            variant = binary.parent.name
            profile = run / f"profile-{number}-{variant}"
            profile.mkdir()
            env = dict(os.environ, CFFIXED_USER_HOME=str(profile), TEXEED_HOME=str(profile / "core"),
                       TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
            result = subprocess.run([binary, HERE / "main.tex", variant], env=env, capture_output=True,
                                    text=True, timeout=20)
            if result.returncode:
                print(result.stdout + result.stderr, flush=True)
                result.check_returncode()
            row = json.loads(result.stdout)
            print(f"{number} {variant}: {row}", flush=True)
            if number:
                samples[variant].append(row)
    (run / "native.json").write_text(json.dumps(samples, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
