#!/usr/bin/env python3
"""Measure ordinary AppKit answer tables using the KUMA Markdown fixture."""
import argparse
from hashlib import sha256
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
EMPTY_CELL_ANSWER = (HERE / "empty-cell.md").read_text().rstrip("\n")
BASELINES = ROOT / "tests/performance-baselines"
REFERENCE = json.loads((BASELINES / "macos-ai-ordinary-table-0629-20261209/kuma.json").read_bytes())
CELL_STYLE = json.loads((BASELINES / "macos-ai-ordinary-table-20261207/kuma.json").read_bytes())


def seed(folder, answer=ANSWER):
    project, home, core = (folder / name for name in ("project", "home", "core"))
    for path in (project, home):
        path.mkdir(parents=True)
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    turn = dict(Id="tables", Question="普通表格对照", Answer=answer, CreatedAt=STAMP, SentAt=STAMP, AnsweredAt=STAMP,
                Segments=[dict(Id="tables-answer", Kind="final", Text=answer, CreatedAt=STAMP)])
    conversation = dict(Id="root", Title="普通表格对照", Draft="保留未发送草稿", Permission=0, Turns=[turn])
    store.write_text(json.dumps(dict(ActiveConversationId="root", FutureData={"keep":True}, Conversations=[conversation]), ensure_ascii=False))
    return project, home, core, store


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
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="ordinary-tables-"))
    print("Evidence:", run, flush=True)
    candidate = args.probe or build(run, ROOT / SOURCE, "candidate", HERE / "Probe.swift")

    def trial(program, key, theme, *, empty_cell=False):
        answer = EMPTY_CELL_ANSWER if empty_cell else ANSWER
        project, home, core, book = seed(run / key, answer)
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        options = ["--empty-cell"] if empty_cell else []
        call = subprocess.run([program, project, theme, *options], capture_output=True, env=env, text=True, timeout=32)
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

    report = {"verification": {theme: trial(candidate, theme, theme) for theme in ("dark", "light")}}
    report["emptyCell"] = {theme: trial(candidate, f"empty-{theme}", theme, empty_cell=True)["captures"]
                           for theme in ("dark", "light")}
    if not args.raw:
        for captures in report["emptyCell"].values():
            for cell in captures:
                expected_hit = REFERENCE["emptyCellHitInClip"][str(cell["pane"])]
                assert all(abs(a-b) < .05 for a, b in zip(cell["hit"], expected_hit)), cell
                assert cell["clickFocus"] == "table reader" and "Reply" in cell["tabFocus"], cell
                assert cell["clickSelection"] == REFERENCE["cellClickSelection"], cell
                assert cell["verticalRailWidth"] == REFERENCE["panes"][str(cell["pane"])]["verticalRail"]["width"], cell
                assert cell["verticalRailThumb"] == REFERENCE["readingRailThumb"]["withoutOverflow"], cell
        for theme, sample in report["verification"].items():
            for capture in sample["captures"]:
                assert len(capture["tables"]) == 2
                pane = REFERENCE["panes"][str(capture["pane"])]
                for part, rect in pane.items():
                    for edge, expected in rect.items():
                        assert abs(capture[part][edge] - expected) < .05, (part, capture[part], rect)
                for actual in capture["tables"]:
                    ref = REFERENCE["frames"][f"{actual['id']}/{capture['pane']}"]
                    assert abs(ref["viewport"] - actual["viewport"]) < 0.05, (ref, actual)
                    assert len(ref["columns"]) == len(actual["columns"])
                    assert len(ref["rows"]) == len(actual["rowHeights"])
                    assert all(abs(a-b) < 0.08 for a,b in zip(ref["columns"], actual["columns"])), (ref, actual)
                    assert all(abs(a-b) < 0.08 for a,b in zip(ref["rows"], actual["rowHeights"])), (ref, actual)
                    assert abs(actual["scrollEnd"] - ref["scrollEnd"]) < 0.08, (ref, actual)
                    assert abs(actual["leadingFromBody"]) < .03
                    assert abs(actual["paneX"] - REFERENCE["tableLeft"]) < .05
                    assert abs(actual["precedingGap"] - ref["precedingGap"]) < .08
                    assert abs(actual["followingGap"] - ref["followingGap"]) < .08
                    assert actual["railHeight"] == ref["horizontalRailHeight"]
                    assert actual["lastCellTextComplete"] == ref["lastCellTextComplete"], (ref, actual["lastCellTextComplete"])
                    assert actual["lastCellTextPartlyVisible"] == ref["lastCellTextPartlyVisible"], (ref, actual["lastCellTextPartlyVisible"])
                    if actual["id"] == "A":
                        assert actual["clickFocus"] == "table reader" and "Reply" in actual["tabFocus"]
                        assert actual["clickSelection"] == REFERENCE["cellClickSelection"]
                    for row in actual["rows"]:
                        leading = 9
                        for column, cell in enumerate(row):
                            lines = cell["lines"]
                            assert abs(lines[0]["firstX"] - leading) < .04
                            assert abs(lines[0]["baseline"] - cell["rowTop"] - CELL_STYLE["firstBaselineFromRow"]) < .02
                            assert all(abs(line["height"] - CELL_STYLE["linePitch"]) < .02 for line in lines)
                            assert all(line["pointSize"] == 18 for line in lines) and cell["align"] == 0
                            assert cell["lineColor"] == CELL_STYLE["colors"][theme]["line"]
                            leading += ref["columns"][column]
                    assert all(cell["header"] == CELL_STYLE["colors"][theme]["header"] for cell in actual["rows"][0])
                    line = actual["rows"][1][1]["lines"][0]
                    assert any("PlexSans" in face for face in line["inkFaces"]) if actual["id"] == "A" else line["pointSize"] == 18
                    assert any("HiraginoSansGB-W3" in face for face in actual["rows"][1][0]["lines"][0]["inkFaces"])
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
            result = {name: trial(program, f"{name}-{i}", "dark") for name, program in editions}
            if i:
                pairs.append(result)
            print("pair", i, flush=True)
        report["pairs"] = pairs
        report["pairedMedianDelta"] = {metric: statistics.median(
            sample["candidate"][metric] - sample["before"][metric] for sample in pairs)
            for metric in ("loadMs", "netHeapBytes", "resizeMs", "visibleControls")}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
