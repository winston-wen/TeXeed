#!/usr/bin/env python3
"""Measure unresolved and resolved native display formulas without touching saved projects."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import re
import shutil
import statistics
import subprocess
import tempfile
import zlib

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
BASE = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
ROOT = BASE["ROOT"]
SOURCE = BASE["SOURCE"]
build = BASE["build"]
STAMP = "2026-12-07T00:00:00Z"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-formula-placeholder")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="formula-"))
    print("Evidence:", run, flush=True)
    project = run / "project"
    project.mkdir()
    core = run / "core"
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    home = run / "home"
    fontDir = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
    fontDir.mkdir(parents=True)
    font = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI/seguisym.ttf"
    if font.exists():
        shutil.copy2(font, fontDir)
    answer = ("# 公式组\n\n保留前一段公式的文字。\n\n## 子标题\n\n"
              "子段回源点，带编号的行间公式留在这个子节。\n\n$$\nz=a+b\\label{mark}\n$$\n\n"
              "子节合成长段。用于观察公式行前后的基线。\n\n" +
              "后文。\n\n" * 16)
    book = {"ActiveConversationId": "root", "Conversations": [
        {"Id": "root", "Title": "公式行原生夹具", "Draft": "保留草稿", "Permission": 0,
         "ReadingTurnId": "t", "ReadingTurnOffset": 16, "ReadingOffset": 24, "Turns": [
            {"Id": "t", "Question": "对照行间公式行框", "Answer": answer, "CreatedAt": STAMP, "SentAt": STAMP,
             "AnsweredAt": STAMP, "Segments": [{"Id": "answer", "Kind": "final", "Text": answer, "CreatedAt": STAMP}]}
        ]}]}
    env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
    probe = args.probe.resolve() if args.probe else build(run, ROOT / SOURCE, "candidate", HERE / "Probe.swift")
    def trial(executable, width, light=False, capture=None):
        store.write_text(json.dumps(book, ensure_ascii=False), encoding="UTF-8")
        environment = dict(env, TEXEED_TEST_LIGHT="1" if light else "0")
        if capture:
            capture.mkdir()
            environment["TEXEED_PRINT_FORMULA_ROW"] = str(capture)
        sample = subprocess.run([executable, project, str(width)], text=True, stdout=subprocess.PIPE,
                                env=environment, check=True, timeout=45)
        return json.loads(sample.stdout.strip().splitlines()[-1])

    def vector(path):
        document = path.read_bytes()
        assert not re.search(rb"/Subtype\s*/Image\b", document), path
        paths = 0
        for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", document, re.S):
            try:
                commands = zlib.decompress(stream)
            except zlib.error:
                continue
            assert not re.search(rb"(?:^|\s)BI\s+", commands), path
            paths += len(re.findall(rb" [mclfh](?: |\n)", commands))
        assert paths > 0, path
        return {"imageObjects": 0, "inlineImages": 0, "pathOperators": paths}

    def validate(states, width, light):
        pending, ready = states
        assert pending["pending"] and not ready["pending"]

        def close(actual, expected, tolerance=0.08):
            assert abs(actual - expected) < tolerance, (actual, expected)

        for actual, reference in zip(states, [(19.06, 23.0766667, 17.56, 21.9233333),
                                              (85.262024, 18.0999839, 15.3749908, 19.434992)]):
            figure_width, figure_height, figure_baseline, number_baseline = reference
            close(actual["figure"][0], figure_width)
            close(actual["figure"][1], figure_height)
            close(actual["figureBaseline"], figure_baseline)
            close(actual["row"][1], figure_height + 12)
            close(actual["formulaInRow"][0], 128)
            close(actual["formulaInRow"][1], figure_baseline + 6)
            # The main reader gives the formula row the 22 DIP reclaimed at its right edge in 0.6.28.
            close(actual["number"][0] + 12 + 15.158, width - 79)
            close(actual["number"][1], number_baseline)
            close(actual["before"], -15.95)
            close(actual["after"] - actual["row"][1], 32.1767)
            for value, target in zip(actual["numberPaint"], (101, 109, 118) if light else (195, 183, 184)):
                close(value * 255, target)
        close(pending["viewportY"] - ready["viewportY"], 4.9766667)
        close(pending["anchorOnScreen"], ready["anchorOnScreen"])

    measurements = {}
    for width in (876, 520):
        for light in (False, True):
            states = trial(probe, width, light)
            validate(states, width, light)
            measurements[f"{width}/{'light' if light else 'dark'}"] = states
            print(f"PASS {width}, {'light' if light else 'dark'}: pending and resolved actual formula and caption, adjacent lines and cold viewport", flush=True)

    prints = run / "formula-vectors"
    validate(trial(probe, 876, capture=prints), 876, False)
    report = {"functional": measurements, "vectors": {state: vector(prints / f"{state}.pdf")
                                                     for state in ("pending", "resolved")}}
    print("PASS pending ellipsis and ready formula verify as paths in PDF", flush=True)
    if args.baseline:
        archived = run / "historical"
        archived.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", archived], input=subprocess.check_output(
            mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT), check=True)
        ref = build(run, archived / SOURCE, "baseline", HERE / "Probe.swift")
        pairs = []
        for i in range(args.pairs + 1):
            pair = {}
            variants = [("before", ref), ("candidate", probe)]
            for label, executable in variants if i % 2 == 0 else reversed(variants):
                pair[label] = trial(executable, 876)
            if i:
                pairs.append(pair)
            print("Pair", i, flush=True)
        metrics = ("elapsedMs", "heap", "controls")
        report.update({"baseline": args.baseline, "paired": pairs,
                       "pairedMedianDelta": [{m: statistics.median(p["candidate"][i][m] - p["before"][i][m] for p in pairs)
                                              for m in metrics} for i in (0, 1)]})
        print(json.dumps(report["pairedMedianDelta"]))
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")



if __name__ == "__main__":
    main()
