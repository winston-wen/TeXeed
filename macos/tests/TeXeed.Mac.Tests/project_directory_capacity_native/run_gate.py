#!/usr/bin/env python3
"""Pause the actual directory worker before publication to exercise newer UI intent."""

import argparse
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

from run import HERE, ROOT, prepare_fixture

SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build_probe(folder):
    source = folder / "instrumented"
    shutil.copytree(ROOT / SWIFT, source / SWIFT)
    catalog = source / SWIFT / "ProjectFileCatalog.swift"
    text = catalog.read_text()
    point = "        try Task.checkCancellation()\n        return .init(files: orderedFiles"
    assert text.count(point) == 1
    catalog.write_text(text.replace(point, "        NativeDirectoryScanGate.pause(root: request.root)\n" + point, 1))
    shutil.copy2(HERE / "ScanGate.swift", source / SWIFT / "ScanGate.swift")
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    return build(source, folder / "probe", "Probe.swift", ("-O", "-j", "4"), foreground=False)


def gate_case(probe, bridge, folder, mode, gate_count):
    folder.mkdir()
    main, manifest, home = prepare_fixture(folder)
    gates = folder / "gate"
    gates.mkdir()
    second = folder / "second-project"
    second.mkdir()
    (second / "main.tex").write_bytes(main.read_bytes())
    (second / "second-only.txt").write_bytes(b"SECOND PROJECT\n")
    env = dict(os.environ, TEXEED_HOME=str(folder / "core"), CFFIXED_USER_HOME=str(home),
               TEXEED_MAC_BRIDGE=str(bridge.resolve()), TEXEED_CAPACITY_GATE_ROOT=str(main.parent),
               TEXEED_CAPACITY_GATE_FOLDER=str(gates), TEXEED_CAPACITY_GATE_COUNT=str(gate_count))
    result = subprocess.run([probe.resolve(), main, manifest, "--expect-complete", "--scan-gate", mode], env=env,
                            text=True, capture_output=True, timeout=42)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    assert not list(gates.glob("timed-out-*"))
    return json.loads(result.stdout)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-project-directory-capacity")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="gate-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    probe = args.probe or build_probe(folder)
    result = dict(generation=gate_case(probe, args.bridge, folder / "generation", "generation", 2),
                  projectSwitch=gate_case(probe, args.bridge, folder / "project-switch", "switch", 1),
                  reopenExpanded=gate_case(probe, args.bridge, folder / "reopen-expanded", "expansion", 1))
    (folder / "gated-functional.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print("PASS live query, source focus, watcher generation and project switch during the actual background scan", flush=True)
