#!/usr/bin/env python3
"""Inspect native source text and ruler geometry in an offscreen AppKit window."""

import argparse
import json
import os
from pathlib import Path
import sys
import runpy
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/source-gutter/native", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--candidate-binary", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--verify", action="store_true", help="Assert the native Windows geometry and painted ink with Sarasa SC installed")
    parser.add_argument("--highlight", action="store_true", help="Also verify actual current-line fill and benchmark caret movement")
    parser.add_argument("--empty-baseline", action="store_true", help="Verify the ruler while filling an empty document, undoing, and composing text")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    def source_flags(root):
        preferences = root / "src/TeXeed.Mac/Sources/TeXeedMac/SourceFontPreferences.swift"
        return ("-D", "SOURCE_FONT_PREFERENCES") if preferences.is_file() else ()

    candidate = args.candidate_binary or build(ROOT, run / "candidate", "Probe.swift",
                                               source_flags(ROOT), foreground=not args.empty_baseline)

    def sample(binary, directory, mode):
        directory.mkdir()
        home = directory / "home"
        home.mkdir()
        env = dict(os.environ, TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
                   TEXEED_HOME=str(directory / "state"), CFFIXED_USER_HOME=str(home))
        result = subprocess.run([binary.resolve(), directory, mode], env=env, text=True, stdout=subprocess.PIPE, timeout=25)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        return result.stdout

    mode = "--verify-highlight" if args.highlight else "--verify" if args.verify else "--geometry"
    if args.empty_baseline:
        mode = "--verify-empty-baseline"
    (run / "geometry.jsonl").write_text(sample(candidate, run / "geometry", mode), encoding="utf-8")
    if args.measure:
        baseline = args.baseline_binary
        if baseline is None:
            previous = run / "previous"
            previous.mkdir()
            revision = args.baseline or ("a055657" if args.empty_baseline else "a867601")
            archive = subprocess.check_output(mac_history.archive(revision, "src/TeXeed.Mac/Sources/TeXeedMac"), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
            baseline = build(previous, run / "baseline", "Probe.swift", source_flags(previous),
                             foreground=not args.empty_baseline)
        if args.empty_baseline:
            baseline_geometry = sample(baseline, run / "baseline-geometry", "--before-empty-baseline")
            (run / "baseline-geometry.jsonl").write_text(baseline_geometry, encoding="utf-8")
        pairs = []
        mode = "--measure-empty-baseline" if args.empty_baseline else "--measure-highlight" if args.highlight else "--measure"
        versions = [("baseline", baseline, mode), ("candidate", candidate, mode)]
        if args.highlight and not args.empty_baseline:
            versions.append(("baselineRedraw", baseline, "--measure-highlight-redraw"))
        for index in range(args.measure + 1):
            pair = {}
            for name, binary, measure in versions[::(-1 if index % 2 else 1)]:
                pair[name] = json.loads(sample(binary, run / f"{index:02}-{name}", measure))
            if index:
                pairs.append(pair)
        (run / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
