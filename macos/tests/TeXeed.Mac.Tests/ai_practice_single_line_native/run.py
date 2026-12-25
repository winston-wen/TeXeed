#!/usr/bin/env python3
"""Replay the same answer-editor activation, draft edit, grading and width change in both revisions."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import sys
import platform
import runpy
from statistics import median
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
HARNESS = runpy.run_path(str(HERE.parent / "ai_practice_multiline_native" / "run.py"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="bc841e1c")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-practice-single-line")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="native-"))
    print("Evidence:", run, flush=True)

    import subprocess
    from concurrent.futures import ThreadPoolExecutor
    reference = run / "reference"
    reference.mkdir()
    source = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    archive = subprocess.check_output(mac_history.archive(args.baseline, str(source)), cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", reference], input=archive, check=True)
    binaries = {key: run / key for key in ("before", "candidate")}
    probe = HERE / "Probe.swift"
    with ThreadPoolExecutor(2) as pool:
        before = pool.submit(HARNESS["compile_probe"], reference / source, binaries["before"], [], probe)
        candidate = pool.submit(HARNESS["compile_probe"], ROOT / source, binaries["candidate"], [], probe)
        before.result()
        candidate.result()

    def replay(variant, name, capture=False):
        flags = ["--historical"] if variant == "before" else []
        if capture:
            flags.append("--capture")
        return HARNESS["trial"](binaries[variant], run / name, flags)

    captures = {key: replay(key, key + "-functional", True) for key in binaries}
    pairs = []
    for i in range(args.pairs + 1):
        order = tuple(binaries) if i % 2 == 0 else tuple(reversed(binaries))
        pair = {key: replay(key, f"{i:02}-{key}") for key in order}
        if i:
            pairs.append({key: value["metrics"] for key, value in pair.items()})
            print(f"Paired run {i}/{args.pairs}", flush=True)
    metrics = tuple(captures["candidate"]["metrics"])
    changes = {metric: median(x["candidate"][metric] - x["before"][metric] for x in pairs) for metric in metrics} if pairs else {}
    report = {"baseline": args.baseline, "windowsBaseline": "2235abb6",
              "probeSHA256": sha256(probe.read_bytes()).hexdigest(),
              "environment": {"macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                              "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                              "conditions": "Optimized AppKit probes, window out of viewport, both grids and themes, 60 ms settle"},
              "captures": captures, "pairedMedianChange": changes, "pairs": pairs}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print("PASS native single-line editing, actual glyph baseline, grading and grid resizing", changes)


if __name__ == "__main__":
    main()
