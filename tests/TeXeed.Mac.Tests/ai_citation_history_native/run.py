#!/usr/bin/env python3
"""Replay the Windows snapshot-history fixture through the AppKit reader and production bridge."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
OLD = r"w'-w_0=\delta"
NEW = r"\delta_0=w'-w_0=\delta_1"
COMMENT = "改公式 6，加入我设立的差值。"
STAMP = "2026-12-05T01:30:00Z"


def seed(project, core, directory):
    equation = lambda tex: "$$" + tex + r"\label{difference}\tag{6}$$"
    segment = "source-answer"
    parts = ["先看两个差值。" * 200, equation(OLD), "这是后文。"]

    def version(id, rows, following_link):
        return dict(Id=id, Author="ai", At=STAMP, Sources={segment: "\n\n".join(rows)}, Rows=[
            dict(Id=f"{segment}/{index}", SegmentId=segment, Text=text, Level=0, Locked=index == 1,
                 Links=[dict(Id="turn:citing:0", Offset=len(text), Label="[16]")] if following_link and index == 1 else [])
            for index, text in enumerate(rows)
        ])

    original = version("original", parts, True)
    unrelated = version("unrelated", [*parts[:2], "只调整最后这句话。"], True)
    changed = version("changed", [parts[0], equation(NEW), "只调整最后这句话。"], True)
    original_source = original["Sources"][segment]

    def turn(id, question, answer, collapsed=False):
        return dict(Id=id, Question=question, Prompt=question, Answer=answer, CreatedAt=STAMP,
                    SentAt=STAMP, AnsweredAt=STAMP, Collapsed=collapsed)

    source = turn("source", "第九轮的两个差值有什么关系？", original_source)
    citation = turn("citing", "批注", r"请看公式 \eqref{9:difference}。")
    citation["Prompt"] = ""
    anchor = dict(TurnId="source", SegmentId=segment, Offset=0, Length=20, Quote="$$" + OLD + "$$",
                  Revision=sha256(original_source.encode()).hexdigest().upper(), PreviewKind="formula", PreviewSource=OLD,
                  PreviewNumber="6")
    citation["SentAnnotations"] = [dict(Id="receipt", Title="会话引用", Question=COMMENT, AnswerAnchor=anchor,
        __texeed_session_excerpt_v1=dict(Version=1, SourceConversationId="root"))]
    turns = [turn(f"prior-{index}", "先前的问题", "先前的回答。", True) for index in range(1, 9)] + [source]
    turns += [turn(f"later-{index}", "其他问题", "其他回答。", True) for index in range(10, 16)] + [citation]
    conversation = dict(Id="root", Title="会话引文", Draft="保留未送出的草稿", Permission=0, Turns=turns)
    data = dict(ActiveConversationId="root", Conversations=[conversation])
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    cache = core / "ai/math-svg"
    cache.mkdir()
    for tex in (OLD, NEW):
        key = sha256(f"latex-svg-v1\nTrue\n{tex}".encode()).hexdigest().upper()
        shutil.copy2(ROOT / "tests/TeXeed.AppTests/Fixtures/revision" / (key + ".svg"), cache / (key + ".svg"))

    stages = []
    for histories in ([], [original, unrelated], [original, unrelated, changed]):
        source["RevisionHistory"] = histories or None
        file = directory / f"stage-{len(stages)}.json"
        file.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        stages.append(file)
    shutil.copy2(stages[0], store)
    return store, stages


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/citation-history/native", type=Path)
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--baseline-sources", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--measure-only", action="store_true")
    args = parser.parse_args()
    if args.measure and not (args.baseline_sources and args.baseline_bridge):
        parser.error("--measure needs baseline sources and baseline bridge")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    project, core, home = (run / name for name in ("Project", "Core", "Home"))
    project.mkdir()
    home.mkdir()
    store, stages = seed(project, core, run)
    build = runpy.run_path(str(HERE.parent / "ai_reader_interactions_native/run.py"))["build"]
    build.__globals__["HERE"] = HERE
    candidate = build(ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", run / "candidate")
    env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home))
    bridge = args.bridge.resolve()

    def probe(binary, runtime, mode):
        shutil.copy2(stages[0], store)
        completed = subprocess.run([binary, project, store, *stages, mode], timeout=55, check=True, text=True,
            stdout=subprocess.PIPE, env=dict(env, TEXEED_MAC_BRIDGE=str(runtime)))
        print(completed.stdout, end="", flush=True)
        return completed.stdout

    if not args.measure_only:
        raw = probe(candidate, bridge, "functional")
        (run / "functional.log").write_text(raw, encoding="utf-8")
        saved = json.loads(store.read_text())["Conversations"][0]
        anchor = saved["Turns"][-1]["SentAnnotations"][0]["AnswerAnchor"]
        assert anchor["PreviewSource"] == OLD and anchor["Quote"] == "$$" + OLD + "$$"
        assert saved["Draft"] == "保留未送出的草稿"

    if args.measure:
        baseline = build(args.baseline_sources.resolve(), run / "baseline", baseline=True)
        pairs = []
        choices = [("baseline", baseline, args.baseline_bridge.resolve()), ("candidate", candidate, bridge)]
        for index in range(args.measure + 1):
            record = {}
            for name, binary, runtime in choices[::(-1 if index % 2 else 1)]:
                report = probe(binary, runtime, "measure")
                record[name] = json.loads(report.strip().splitlines()[-1])
            if index:
                pairs.append(record)
        (run / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
