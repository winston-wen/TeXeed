#!/usr/bin/env python3
"""Use the original double-table fixture for a real AppKit Tab-and-type sequence."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

from run import FIXTURE, HERE, ROOT


def replay(probe, bridge, folder, scenario, gated=False):
    folder.mkdir()
    fixture = folder / FIXTURE.name
    original = FIXTURE.read_bytes()
    fixture.write_bytes(original)
    original_mtime = fixture.stat().st_mtime_ns
    home = folder / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(bridge))
    if gated:
        gate = folder / "gate"
        gate.mkdir()
        wrapped = folder / "bridge-wrapper"
        wrapped.write_bytes((HERE.parent / "ai_project_save_markdown_native/cell_gate.py").read_bytes())
        wrapped.chmod(0o700)
        env.update(TEXEED_MAC_BRIDGE=str(wrapped), TEXEED_CELL_SAVE_GATE=str(gate),
                   TEXEED_CELL_SAVE_BRIDGE=str(bridge))
    result = subprocess.run([probe, fixture, scenario], env=env, capture_output=True, text=True, timeout=35)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    assert fixture.read_bytes() == original and fixture.stat().st_mtime_ns == original_mtime
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-markdown-cell-tab")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="tab-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    probe = args.probe or build(ROOT, run / "candidate", "Probe.swift", ("-O", "-j", "4"), foreground=False)
    probe, bridge = probe.resolve(), args.bridge.resolve()
    results = dict(fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(),
                   uninterrupted=replay(probe, bridge, run / "uninterrupted", "--tab-sequence"),
                   pendingProductionBridge=replay(probe, bridge, run / "gated", "--tab-sequence", gated=True),
                   leavingFirstCell=replay(probe, bridge, run / "leaving-first", "--tab-leading"),
                   crossingRowAndBack=replay(probe, bridge, run / "round-trip", "--tab-round-trip"))
    (run / "functional.json").write_text(json.dumps(results, indent=2, ensure_ascii=False) + "\n")
    print("PASS native Tab filling, both table edges, and Tab/Shift+Tab across a row", flush=True)


if __name__ == "__main__":
    main()
