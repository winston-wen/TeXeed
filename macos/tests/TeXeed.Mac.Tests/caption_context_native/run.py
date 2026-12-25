#!/usr/bin/env python3
"""Exercise the caption menu with AppKit windows and events."""

import argparse
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(run, variant, revision=None):
    folder = run / variant
    folder.mkdir()
    if revision:
        source_path = SOURCE / "TeXeedWindow.swift"
        wrapper = folder / "TeXeedWindow.swift"
        wrapper.write_bytes(subprocess.check_output(["git", "show", mac_history.source(f"{revision}:{source_path}")], cwd=REPO))
        sources = [wrapper]
        defines = []
    else:
        sources = [REPO / SOURCE / name for name in ("TeXeedWindow.swift", "CaptionWindowMenu.swift",
                                                          "ProjectWindowPlacement.swift")]
        defines = ["-D", "CAPTION_CANDIDATE"]
    executable = folder / "probe"
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-parse-as-library", *defines,
                    *sources, HERE / "Probe.swift", "-o", executable], check=True, timeout=45)
    return executable


def execute(executable, run, name, arguments=()):
    profile = run / name
    profile.mkdir()
    result = subprocess.run([executable, *arguments], env=dict(os.environ, CFFIXED_USER_HOME=str(profile)),
                            text=True, capture_output=True, timeout=30)
    log = result.stdout + result.stderr
    (profile / "probe.log").write_text(log)
    print(log, end="", flush=True)
    result.check_returncode()
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", default=REPO / "artifacts/macos-caption-context", type=Path)
    parser.add_argument("--before", help="Collect seven performance pairs against this older revision")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="caption-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    after = build(run, "candidate")
    execute(after, run, "functional")
    if not args.before:
        return

    before = build(run, "baseline", args.before)
    samples = {"before": [], "after": [], "nativeControl": []}
    binaries = [("before", before, ("--baseline",)), ("after", after, ()),
                ("nativeControl", before, ("--baseline", "--native-control"))]
    for number in range(8):
        for variant, binary, switches in (binaries if number % 2 == 0 else reversed(binaries)):
            output = execute(binary, run, f"{number}-{variant}", ("--measure", *switches))
            if number:
                samples[variant].append(json.loads(output))
    (run / "native.json").write_text(json.dumps(samples, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
