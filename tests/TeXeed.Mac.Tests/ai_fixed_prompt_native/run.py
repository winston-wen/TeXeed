#!/usr/bin/env python3
"""Verify native modal state and client coordinates of the three compact AI forms."""
import argparse
import json
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SUPPORT = runpy.run_path(str(HERE.parent / "ai_related_revision_native/run.py"))
REFERENCE = ROOT / "tests/performance-baselines/macos-ai-fixed-prompts-20261207/kuma.json"


def compare(result):
    ref = json.loads(REFERENCE.read_text())
    for phase, observed in result.items():
        if phase == "foreground":
            continue
        expected = ref["forms"][phase]
        assert observed["client"][:2] == expected["client"][:2], (phase, "client inset", observed, expected)
        for key in ("window", "client"):
            assert max(abs(a-b) for a,b in zip(observed[key], expected[key], strict=True)) <= .5, (phase, key, observed, expected)
        roles = {item["role"]:item["box"] for item in observed["roles"]}
        for key, bounds in expected["roles"].items():
            assert roles[key] == bounds, (phase, key, roles[key], bounds)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    path = Path(tempfile.mkdtemp(prefix="fixed-prompts-", dir=args.output.resolve()))
    print(path, flush=True)
    exe = args.probe.resolve() if args.probe else SUPPORT["build"](ROOT, path, args.app.resolve() / "Contents/Resources", [], HERE / "Probe.swift")
    result = subprocess.run([exe], capture_output=True, text=True, timeout=40)
    (path / "native.log").write_text(result.stdout+result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout+result.stderr)
    value = json.loads(result.stdout.splitlines()[-1])
    (path / "native.json").write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
    compare(value)
    print(result.stdout, end="")


if __name__ == "__main__":
    main()
