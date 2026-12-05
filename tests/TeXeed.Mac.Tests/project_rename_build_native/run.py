#!/usr/bin/env python3
"""Drive native file rename during a real pending source save and TeX compilation."""

import argparse
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
WORKSPACE_RENAME = HERE.parent / "project_rename_native/run.py"


def exercise(folder, probe, bridge, baseline, stage, fixtures, *, diagnose_warning_order=False):
    project = folder / "project"
    project.mkdir(parents=True)
    for name, content in fixtures.items():
        (project / name).write_bytes(content.encode())
    (project / "second.tex").write_bytes(b"\\documentclass{article}\n\\begin{document}Second entry.\\end{document}\n")
    home = folder / "home"
    home.mkdir()
    trace = folder / "trace"
    trace.mkdir()
    binaries = folder / "binaries"
    binaries.mkdir()
    for name, source in {"bridge-gate": "bridge_gate.py", "latexmk": "latexmk_gate.py"}.items():
        destination = binaries / name
        shutil.copyfile(HERE / source, destination)
        destination.chmod(0o700)
    latexmk = Path("/Library/TeX/texbin/latexmk")
    if not latexmk.is_file():
        latexmk = Path(shutil.which("latexmk") or "/missing/latexmk")
    if not latexmk.is_file():
        raise RuntimeError("Real TeX Live latexmk is required for this probe")
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home),
               TEXEED_MAC_BRIDGE=str(binaries / "bridge-gate"), TEXEED_RENAME_REAL_BRIDGE=str(bridge),
               TEXEED_RENAME_TRACE=str(trace), TEXEED_RENAME_REAL_LATEXMK=str(latexmk),
               PATH=str(binaries) + os.pathsep + os.environ.get("PATH", ""))
    flags = ["--baseline"] if baseline else []
    if diagnose_warning_order:
        flags.append("--diagnose-warning-order")
    proc = subprocess.run([probe, "--probe", folder, "--" + stage, *flags], env=env, capture_output=True,
                          text=True, timeout=45)
    (folder / "appkit.log").write_text(proc.stdout + proc.stderr)
    if proc.returncode:
        raise RuntimeError(proc.stdout + proc.stderr)
    receipts = [json.loads(file.read_text()) for file in trace.glob("save-*-finished.json")]
    receipts.sort(key=lambda receipt: receipt["timestamp"])
    expected_receipts = [False, True] if stage == "write-failure" else [True, True] if stage == "explicit" and baseline else [True]
    assert [receipt["ok"] for receipt in receipts] == expected_receipts, receipts
    report = json.loads(proc.stdout.splitlines()[-1])
    report["receiptPaths"] = [file for receipt in receipts for file in receipt["files"]]
    expected_path = report["target"] if stage == "compile" else "main.tex"
    assert set(report["receiptPaths"]) == {expected_path}
    (folder / "native.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--baseline")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--diagnose-warning-order", action="store_true")
    parser.add_argument("--stage", choices=("save", "compile", "explicit", "failure", "write-failure", "all"), default="all")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/project-rename-build-native")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="rename-build-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    helpers = runpy.run_path(str(WORKSPACE_RENAME))
    if args.pairs:
        if not (args.baseline and args.baseline_probe and args.baseline_bridge and args.probe):
            parser.error("--pairs needs the baseline identifier and both prebuilt probes and bridges")
        variants = [("baseline", args.baseline_probe.resolve(), args.baseline_bridge.resolve()),
                    ("candidate", args.probe.resolve(), args.bridge.resolve())]
        report = dict(baseline=args.baseline, warmupPairs=1,
                      macOS=subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
                      hardware=subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip())
        for stage in ("save", "compile"):
            pairs = []
            for index in range(args.pairs + 1):
                pair = {}
                for label, probe, bridge in variants[::(-1 if index % 2 else 1)]:
                    pair[label] = exercise(folder / f"{stage}-{index:02}-{label}", probe, bridge, label == "baseline",
                                           stage, helpers["FIXTURES"])
                for field in ("menuItems", "visibleSidebarControls"):
                    assert pair["baseline"]["menu"][field] == pair["candidate"]["menu"][field], pair
                if index:
                    pairs.append(pair)
            report[stage] = pairs
        (folder / "pairs.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        return
    build = helpers["build"]
    build.__globals__["HERE"] = HERE
    probe = args.probe.resolve() if args.probe else build(folder, args.baseline)
    if args.build_only:
        print(probe)
        return
    for stage in ("save", "compile", "explicit", "failure") if args.stage == "all" else (args.stage,):
        result = exercise(folder / stage, probe, args.bridge.resolve(), bool(args.baseline), stage, helpers["FIXTURES"],
                          diagnose_warning_order=args.diagnose_warning_order)
        print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
