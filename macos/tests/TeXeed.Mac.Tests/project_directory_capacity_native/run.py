#!/usr/bin/env python3
"""Reproduce B64 project filename filtering beyond its synchronous catalogue limit."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def prepare_fixture(folder):
    project, home = folder / "project", folder / "home"
    project.mkdir()
    home.mkdir()
    main = project / "main.tex"
    main.write_bytes(b"\\documentclass{article}\n\\begin{document}\nDirectory capacity fixture.\n\\end{document}\n")
    files = [f"group-{i // 100:02}/capacity-{i:04}.txt" for i in range(2400)]
    for i, name in enumerate(files):
        path = project / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(f"CAPACITY-{i:04}\n".encode())
    manifest = folder / "files.json"
    manifest.write_text(json.dumps(files, indent=2) + "\n")
    return main, manifest, home


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--expect-complete", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-project-directory-capacity")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="capacity-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    probe = args.probe or build(ROOT, folder / "probe", "Probe.swift", ("-O", "-j", "4"), foreground=False)
    main, manifest, home = prepare_fixture(folder)
    env = dict(os.environ, TEXEED_HOME=str(folder / "core"), CFFIXED_USER_HOME=str(home),
               TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
    flags = ["--expect-complete"] if args.expect_complete else []
    result = subprocess.run([probe.resolve(), main, manifest, *flags], env=env, text=True, capture_output=True, timeout=45)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    facts = json.loads(result.stdout)
    facts.update(manifestSHA256=sha256(manifest.read_bytes()).hexdigest(), mainSHA256=sha256(main.read_bytes()).hexdigest())
    (folder / "functional.json").write_text(json.dumps(facts, ensure_ascii=False, indent=2) + "\n")
    print("PASS all 2,400 native matches and exact capacity-0200.txt" if args.expect_complete else
          "REPRODUCED exact native filename filter missing an existing in-project file", flush=True)
