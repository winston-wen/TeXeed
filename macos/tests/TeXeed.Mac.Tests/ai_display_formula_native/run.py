#!/usr/bin/env python3
"""Read actual AppKit formula and label geometry through the same native resize sequence."""
import argparse
from hashlib import sha256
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
SWIFT = "src/TeXeed.Mac/Sources/TeXeedMac"
FIXTURE = ROOT / "tests/performance-fixtures/ai-display-formula-layout.json"
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE


def seed(directory):
    root = directory / "project"
    (root / "assets").mkdir(parents=True)
    (root / "main.tex").write_text("\\documentclass{article}\n\\begin{document}fixture\\end{document}\n")
    data = json.loads(FIXTURE.read_text())
    stamp = "2026-12-06T01:00:00Z"
    before = "".join(f"可见读段 {n}。\n\n" for n in range(1, 20))
    after = "".join(f"下面读段 {n}。\n\n" for n in range(1, 20))
    text = f"{before}前述。\n\n$${data['shortTeX']}$$\n\n后述。\n\n回到公式 \\eqref{{energy}}。\n\n{after}$${data['longTeX']}$$\n\n末尾。"
    turn = dict(Id="formula-geometry", Question="公式编号缩放", Answer=text,
                SentAt=stamp, AnsweredAt=stamp,
                Segments=[dict(Id="formula-width-body", Kind="final", Text=text, CreatedAt=stamp)])
    notebook = dict(ActiveConversationId="formula-width",
                    Conversations=[dict(Id="formula-width", Title="公式尺寸", Draft=data["draft"], Turns=[turn])])
    home = directory / "core"
    index = home / "ai/projects" / (sha256(str(root).upper().encode()).hexdigest().upper() + ".json")
    index.parent.mkdir(parents=True)
    index.write_text(json.dumps(notebook, ensure_ascii=False))
    return root, home


def build(directory, before=None):
    directory.mkdir(parents=True, exist_ok=True)
    if before:
        snapshot = directory / "snapshot"
        snapshot.mkdir()
        archive = subprocess.check_output(mac_history.archive(before, SWIFT), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", snapshot], input=archive, check=True)
    else:
        snapshot = ROOT
    flags = ("-Onone", "-j", "5") + (("-DAI_DISPLAY_FORMULA_BASELINE",) if before else ())
    return BUILD(snapshot, directory / "compiled", "Probe.swift", flags, foreground=False)


def run(binary, directory, bridge, before, measuring=False, compare_number_size=False, wide=False, compare_return=False):
    project, home = seed(directory)
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    args = []
    if compare_return:
        args.append("--compare-return")
    if before:
        args.append("--previous-return" if compare_return else "--baseline-number-font" if compare_number_size else "--baseline")
    if measuring:
        args.append("--measure")
    if wide:
        args.append("--wide")
    with (directory / "native.json").open("w") as output, (directory / "native.log").open("w") as log:
        subprocess.run([binary.resolve(), project, FIXTURE, *args], env=env, stdout=output, stderr=log, check=True, timeout=27)
    return json.loads((directory / "native.json").read_text())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--compare-number-size", action="store_true", help="Use a baseline with the same formula resize behavior")
    parser.add_argument("--compare-return", action="store_true", help="Compare formulas before and after keeping the number with the row")
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--wide", action="store_true", help="check independent horizontal scrolling and complete source actions")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-display-formula-layout")
    options = parser.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    enclosing = Path(tempfile.mkdtemp(prefix="native-", dir=options.output))
    print(enclosing, flush=True)
    if not options.pairs:
        run(options.binary or build(enclosing, options.before), enclosing, options.bridge, options.before,
            compare_number_size=options.compare_number_size, wide=options.wide, compare_return=options.compare_return)
    else:
        if not options.before:
            parser.error("--pairs needs the matching --before revision")
        binaries = {
            "candidate": options.binary or build(enclosing / "candidate-build"),
            "baseline": options.baseline_binary or build(enclosing / "baseline-build", options.before),
        }
        for variant, binary in binaries.items():
            run(binary, enclosing / ("warmup-" + variant), options.bridge, variant == "baseline", measuring=True,
                compare_number_size=options.compare_number_size, wide=options.wide, compare_return=options.compare_return)
        samples = []
        for index in range(options.pairs):
            order = ["baseline", "candidate"] if index % 2 == 0 else ["candidate", "baseline"]
            samples.append({variant: run(binaries[variant], enclosing / f"{index}-{variant}", options.bridge,
                                         variant == "baseline", measuring=True,
                                         compare_number_size=options.compare_number_size, wide=options.wide,
                                         compare_return=options.compare_return) for variant in order})
        (enclosing / "pairs.json").write_text(json.dumps(samples, ensure_ascii=False, indent=2) + "\n")
