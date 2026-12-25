#!/usr/bin/env python3
"""Verify immediate canonical table edits and an actual AppKit marked-text commit."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

from run import HERE, ROOT


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-markdown-canonical-commit")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(folder, flush=True)
    contract = ROOT / "tests/performance-baselines/macos-markdown-body-order-20261206/canonical-contract.json"
    oracle = json.loads(contract.read_text())
    original = oracle["document"].encode("utf-8-sig")
    assert sha256(original).hexdigest() == oracle["fixtureSHA256"]
    compile_probe = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    compile_probe.__globals__["HERE"] = HERE
    executable = args.binary or compile_probe(ROOT, folder, "CanonicalProbe.swift", ("-Onone", "-j", "6"), foreground=False)
    results = {}
    for case in oracle["cases"]:
        sample = folder / case
        sample.mkdir()
        home = sample / "home"
        home.mkdir()
        file = sample / "two-tables-crlf.md"
        file.write_bytes(original)
        mtime = file.stat().st_mtime_ns
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(sample / "core"),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), TEXEED_MAC_MARKDOWN_EDIT=str(args.compiler.resolve()))
        result = subprocess.run([executable.resolve(), file, contract, case, "--require-immediate"], env=env,
                                capture_output=True, timeout=30, text=True)
        (sample / "probe.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(f"{case}: {result.stderr}")
        assert file.read_bytes() == original and file.stat().st_mtime_ns == mtime
        results[case] = json.loads(result.stdout)
        print(f"Passed {case}", flush=True)
    (folder / "evidence.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
