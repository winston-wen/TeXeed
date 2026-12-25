#!/usr/bin/env python3
"""Measure AppKit formula columns and repeated text sweeps with the KUMA fixture."""
import argparse
from hashlib import sha256
from itertools import groupby
import json
import os
from pathlib import Path
import sys
import runpy
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
src = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
ROOT, SOURCE, STAMP, build = (src[k] for k in ("ROOT", "SOURCE", "STAMP", "build"))
ANSWER = (HERE / "fixture.md").read_text().rstrip("\n")
REFERENCE = json.loads((ROOT / "tests/performance-baselines/macos-ai-formula-table-20261208/kuma.json").read_bytes())
LONG_SUM = "+".join(f"a_{{{index}}}" for index in range(1, 37))
INDIVISIBLE = r"\left(" + "+".join(f"a_{{{index}}}" for index in range(1, 25)) + r"\right)"


def seed(folder, answer):
    project, home, core = (folder / name for name in ("project", "home", "core"))
    for path in (project, home):
        path.mkdir(parents=True)
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    turn = dict(Id="tables", Question="核对系数数组", Answer=answer, CreatedAt=STAMP, SentAt=STAMP, AnsweredAt=STAMP,
                Segments=[dict(Id="tables-answer", Kind="final", Text=answer, CreatedAt=STAMP)])
    conversation = dict(Id="root", Title="核对系数数组", Draft="保留未发送草稿", Permission=0, Turns=[turn])
    store.write_text(json.dumps(dict(ActiveConversationId="root", FutureData={"keep":True}, Conversations=[conversation]), ensure_ascii=False))
    return project, home, core, store


def close(actual, expected, tolerance=0.05):
    assert len(actual) == len(expected) and all(abs(a - b) <= tolerance for a, b in zip(actual, expected)), (actual, expected)


def verify(report):
    for sample in report["verification"].values():
        for frame in sample["captures"]:
            ref = REFERENCE["frames"][str(frame["width"])]
            close([frame["viewport"], frame["clipHeight"]], ref["viewport"])
            close(frame["columns"], ref["columns"])
            close([frame["scrollEnd"]], [ref["scrollEnd"]])
            close(frame["thumb"], ref["thumbAtEnd"])
            assert len(frame["boxes"]) == 4 and all(box["fits"] for box in frame["boxes"]), frame
            for ink, target in zip(frame["ink"], ref["ink"], strict=True):
                close(ink, target, 0.65)
            selection = frame["selection"]
            assert selection["startedInComposer"] and selection["focus"], selection
            assert selection["scrollDrift"] == selection["verticalDrift"] == 0, selection
            assert selection["second"] == REFERENCE["selection"]["againCopy"], selection
            assert all(row in selection["first"] for row in ("系数数组", "第一组记录", "第二组记录甲", "第二组记录乙", "$(1,0,0,-1)$")), selection
    for key in ("long", "threeLines"):
        ref = REFERENCE[key]
        for frame in report[key]["captures"]:
            last_row = [box for box in frame["boxes"] if box["row"] == 3]
            lines = [list(line) for _, line in groupby(last_row, lambda box: round(box["baseline"], 5))]
            assert [len(line) for line in lines] == ref["counts"], frame
            close([line[0]["baseline"] for line in lines], ref["baseline"])
            close([line[0]["top"] for line in lines], ref["top"])
            close([frame["clipHeight"]], [ref["clipHeight"]])
            if key == "long":
                x, offset = ref["rightmost"][str(frame["width"])]
                close([line[0]["start"] for line in lines], [x] * len(lines))
                close([line[-1]["end"] - line[0]["start"] for line in lines], ref["width"])
                close([frame["scrollEnd"]], [offset])
                if frame["width"] == 480:
                    assert all(not line[0]["fits"] for line in lines) and frame["backscrollFits"], frame
    for frame in report["wide"]["captures"]:
        last_row = [box for box in frame["boxes"] if box["row"] == 3]
        assert len(last_row) == 1 and frame["columns"][-1] > 360, frame
        close([last_row[0]["end"] - last_row[0]["start"] + 18], frame["columns"][-1:])
        close([last_row[0]["end"]], [frame["viewport"] - 9])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bridge", required=True, type=Path)
    p.add_argument("--output", required=True, type=Path)
    p.add_argument("--probe", type=Path)
    p.add_argument("--baseline")
    p.add_argument("--pairs", type=int, default=7)
    p.add_argument("--raw", action="store_true")
    args = p.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="formula-tables-"))
    print("Evidence:", run, flush=True)
    candidate = args.probe or build(run, ROOT / SOURCE, "candidate", HERE / "Probe.swift")

    def trial(program, key, theme, variant="selection"):
        replacements = {"long": LONG_SUM, "threeLines": LONG_SUM.split("+a_{19}")[0], "wide": INDIVISIBLE}
        answer = ANSWER.replace("(1,0,0,-1)", replacements[variant]) if variant in replacements else ANSWER
        project, home, core, book = seed(run / key, answer)
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        call = subprocess.run([program, project, theme, variant], capture_output=True, env=env, text=True, timeout=32)
        (project.parent / "native.log").write_text(call.stderr)
        if call.returncode:
            raise RuntimeError(call.stderr)
        sample = json.loads(call.stdout.splitlines()[-1])
        (project.parent / "native.json").write_text(json.dumps(sample, ensure_ascii=False, indent=2))
        current = json.loads(book.read_text())
        assert current["FutureData"]["keep"] is True
        assert current["Conversations"][0]["Draft"] == "保留未发送草稿"
        assert current["Conversations"][0]["Turns"][0]["Answer"] == answer
        return sample

    report = {"verification": {theme: trial(candidate, theme, theme) for theme in ("dark", "light")},
              "long": trial(candidate, "long", "dark", "long"),
              "threeLines": trial(candidate, "three-lines", "dark", "threeLines"),
              "wide": trial(candidate, "wide", "dark", "wide")}
    if not args.raw:
        verify(report)
    if args.baseline:
        snapshot = run / "baseline"
        snapshot.mkdir()
        subprocess.run(["tar", "xf", "-", "-C", snapshot], check=True,
                       input=subprocess.check_output(mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT))
        before = build(run, snapshot / SOURCE, "before", HERE / "Probe.swift")
        pairs = []
        for i in range(args.pairs + 1):
            editions = [("before", before), ("candidate", candidate)]
            if i % 2:
                editions.reverse()
            result = {name: trial(program, f"{name}-{i}", "dark", "geometry") for name, program in editions}
            if i:
                pairs.append(result)
            print("pair", i, flush=True)
        report["pairs"] = pairs
        report["pairedMedianDelta"] = {metric: statistics.median(
            sample["candidate"][metric] - sample["before"][metric] for sample in pairs)
            for metric in ("loadMs", "netHeapBytes", "resizeMs", "settledMs", "visibleControls", "visibleViews")}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
