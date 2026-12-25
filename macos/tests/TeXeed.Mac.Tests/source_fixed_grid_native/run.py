#!/usr/bin/env python3
"""Replay the Windows fixed-grid fixture in the native Mac source editor."""

import argparse
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/source-fixed-grid", type=Path)
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--baseline", default="17b9e77")
    settings = parser.parse_args()
    settings.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(dir=settings.output.resolve(), prefix="run-"))
    print("Evidence:", work, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    shutil.copy2(HERE / "Probe.swift", work)
    build.__globals__["HERE"] = work
    candidate = build(ROOT, work / "candidate", "Probe.swift")

    def sample(binary, mode):
        state = tempfile.mkdtemp(dir=work)
        env = dict(os.environ, TEXEED_MAC_BRIDGE=str(settings.bridge.resolve()), TEXEED_HOME=state)
        response = subprocess.run([binary, Path(state) / "fixture.tex", mode], env=env, text=True, capture_output=True, timeout=25)
        if response.returncode:
            print(response.stdout, end="")
            print(response.stderr, end="")
        response.check_returncode()
        return response.stdout

    evidence = sample(candidate, "--geometry")
    (work / "geometry.log").write_text(evidence)
    print(evidence, end="")
    if settings.measure:
        previous = work / "previous"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(settings.baseline, "src/TeXeed.Mac/Sources/TeXeedMac"), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        baseline = build(previous, work / "baseline", "Probe.swift")
        stages = [("default-before", baseline, "--measure-default"), ("default-after", candidate, "--measure-default"),
                  ("arial-before", baseline, "--measure"), ("arial-after", candidate, "--measure")]
        pairs = []
        for index in range(settings.measure + 1):
            data = {name: json.loads(sample(executable, mode))
                    for name, executable, mode in (stages if index % 2 == 0 else stages[::-1])}
            if index:
                pairs.append(data)
        (work / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n")


if __name__ == "__main__":
    main()
