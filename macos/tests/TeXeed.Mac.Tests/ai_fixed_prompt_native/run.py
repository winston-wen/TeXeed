#!/usr/bin/env python3
"""Verify native modal state and client coordinates of the three compact AI forms."""
import argparse
import json
import os
import re
import zlib
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SUPPORT = runpy.run_path(str(HERE.parent / "ai_related_revision_native/run.py"))
REFERENCE = ROOT / "tests/performance-baselines/macos-ai-fixed-prompts-20261207/kuma.json"


def compare(result, current=True):
    ref = json.loads(REFERENCE.read_text())
    if current:
        ref["forms"].update(json.loads((ROOT / "tests/performance-baselines/macos-ai-name-dialogs-20261213/kuma.json").read_text())["forms"])
    for phase, observed in result.items():
        if phase in ("foreground", "metrics"):
            continue
        expected = ref["forms"][phase]
        assert observed["client"][:2] == expected["client"][:2], (phase, "client inset", observed, expected)
        for key in ("window", "client"):
            assert max(abs(a-b) for a,b in zip(observed[key], expected[key], strict=True)) <= .5, (phase, key, observed, expected)
        roles = {item["role"]:item["box"] for item in observed["roles"]}
        for key, bounds in expected["roles"].items():
            assert max(abs(a-b) for a,b in zip(roles[key], bounds, strict=True)) < .001, (phase, key, roles[key], bounds)


def verify_editors(result, theme, folder):
    for name, clip in [("rename", [9, 7, 262, 16.25]), ("bookmark", [9, 7, 313, 16.25])]:
        item = result["metrics"][name]
        assert item["font"] == "Sarasa-Mono-SC-" + ("Light" if theme == "dark" else "Regular"), item
        x,y,w,h = item["clip"]
        assert x <= clip[0] and y <= clip[1] and x+w >= clip[0]+clip[2] and y+h >= clip[1]+clip[3], item
        assert item["x"] == 11 and item["height"] == 16.25, item
        assert abs(item["baseline"] - 19.547) < .01, item
        assert item["home"] == [0, 0] and item["end"][0] == 111 and item["return"] == item["end"], item
        assert item["longWidth"] == (331 if name == "bookmark" else 750), item
        assert item["end"][1] == (419 if name == "bookmark" else 0), item
        assert item["paste"] == "a首行d" and item["selection"] == [1, 2], item
        for state, marker in [("editing", b"9 24.25 cm BT 13 0 0 -13 2 13.547 Tm"), ("idle", b"11 19.547 Tm")]:
            pdf = (folder / f"{name}-{state}.pdf").read_bytes()
            assert not re.search(rb"/Subtype\s*/Image", pdf)
            runs = []
            for m in re.finditer(rb"\bstream\r?\n", pdf):
                try:
                    draw = b" ".join(zlib.decompress(pdf[m.end():]).split())
                except zlib.error:
                    continue
                if b" Tm " in draw:
                    assert b" BI " not in draw
                    runs.append(draw)
            rect = (" ".join(map(str, clip)) + " re W n").encode()
            assert any(marker in draw and rect in draw for draw in runs), (name, state)
            if state == "idle":
                assert any(b"43.5 19.547 Tm" in draw for draw in runs)
            item["drawClip"] = clip


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    path = Path(tempfile.mkdtemp(prefix="fixed-prompts-", dir=args.output.resolve()))
    print(path, flush=True)
    exe = args.probe.resolve() if args.probe else SUPPORT["build"](ROOT, path, args.app.resolve() / "Contents/Resources", [], HERE / "Probe.swift")
    def trial(program, label, theme="dark", capture=False):
        folder = path / label
        folder.mkdir()
        env = dict(os.environ, PROMPT_THEME=theme)
        if capture:
            env["PROMPT_CAPTURE"] = str(folder.resolve())
        result = subprocess.run([program], capture_output=True, text=True, timeout=40, env=env)
        (folder / "native.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        value = json.loads(result.stdout.splitlines()[-1])
        compare(value, program == exe)
        if capture and program == exe:
            verify_editors(value, theme, folder)
        return value

    binaries = {"after": exe}
    if args.baseline_probe:
        binaries["before"] = args.baseline_probe.resolve()
    verification = {label: {theme: trial(binary, label + "-" + theme, theme, True)
                            for theme in ("dark", "light")} for label, binary in binaries.items()}
    (path / "native.json").write_text(json.dumps(verification["after"]["dark"], ensure_ascii=False, indent=2) + "\n")
    report = {"verification": verification, "pairs": []}
    if args.baseline_probe:
        for i in range(args.pairs + 1):
            pair = {label: trial(binaries[label], f"{label}-{i}")["metrics"]
                    for label in (list(binaries) if i % 2 else reversed(binaries))}
            if i:
                report["pairs"].append(pair)
    (path / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print("PASS fixed prompt geometry, editing and modal focus", flush=True)


if __name__ == "__main__":
    main()
