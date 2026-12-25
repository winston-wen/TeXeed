#!/usr/bin/env python3
"""Follow saved same-conversation links via AppKit input in prose and real tables."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "ai_viewport_native"))
from run import ROOT, SOURCE, STAMP, build

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

DRAFT = "未发送的草稿不能被跳转改动"
QUOTE = "可点击的同轮追问"

def build_button_probe(run, sources, label):
    probe = build(run, sources, label, HERE / "Probe.swift")
    # Use the release's vector face; AppKit's system fallback has different advances.
    assets = probe.parents[1] / "Resources/Assets"
    for name in ("Noto-COLRv1.ttf", "TeXeedTwemojiVector.ttf"):
        shutil.copy2(ROOT / "prototypes/ai-chat-v02/fonts" / name, assets / "Fonts")
    (assets / "Emoji").mkdir()
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Emoji/index.json", assets / "Emoji")
    return probe


def fixture(notebook, source):
    answer_one = ("这是第一段，" + QUOTE + "，这一行在来源轮。") if source == "body" else (
        "含引用的表格。\n\n| 左列 | 右列 |\n| --- | --- |\n| " + QUOTE + " | 保持格内内容 |"
    )
    turns = []
    for i in range(1, 10):
        answer = answer_one if i == 1 else (f"第 {i} 轮正文保留。\n\n" * 7)
        question = "目标问题三" if i == 3 else f"问题 {i}"
        group = 2 <= i <= 4
        turns.append({"Id": f"turn-{i}", "Question": question, "Prompt": question, "Answer": answer,
                      "Collapsed": group, "FoldGroup": "group-2-4" if group else None,
                      "CreatedAt": STAMP, "SentAt": STAMP, "AnsweredAt": STAMP,
                      "FutureTurn": {"keep": i},
                      "Segments": [{"Id": f"answer-{i}", "Kind": "final", "Text": answer, "CreatedAt": STAMP}]})
    turns[2]["SentAnnotations"] = [{"Id": "saved-reference", "Number": 1, "Question": "", "Title": "原文",
        "AnswerAnchor": {"TurnId": "turn-1", "SegmentId": "answer-1", "Quote": QUOTE, "Revision": "original",
                         "Offset": answer_one.index(QUOTE), "Length": len(QUOTE)}}]
    turns[3]["SentAnnotations"] = [{**turns[2]["SentAnnotations"][0], "Id": "adjacent-reference"}]
    notebook.write_text(json.dumps({"ActiveConversationId": "root", "FutureNotebook": {"keep": True},
        "Conversations": [{"Id": "root", "Title": "跳转夹具", "Permission": 0,
                           "Draft": DRAFT, "Turns": turns}]}, ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-turn-link-focus")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="focus-"))
    print("Evidence:", run, flush=True)
    project = run / "project"
    project.mkdir()
    core = run / "core"
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    home = run / "home"
    home.mkdir()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), CFFIXED_USER_HOME=str(home))
    probe = args.probe or build_button_probe(run, ROOT / SOURCE, "candidate")

    def trial(program, width, source, edition, mode="verify", theme="dark"):
        fixture(notebook, source)
        proc = subprocess.run([program, project, str(width), source, edition, mode, theme],
                              env=env, check=True, text=True, capture_output=True, timeout=20)
        book = json.loads(notebook.read_text())
        conversation = book["Conversations"][0]
        assert conversation["Draft"] == DRAFT and book["FutureNotebook"]["keep"]
        assert [t["FutureTurn"]["keep"] for t in conversation["Turns"]] == list(range(1, 10))
        assert [(bool(t.get("Collapsed")), t.get("FoldGroup")) for t in conversation["Turns"][1:4]] == [
            (True, None), (False, None), (True, None)]
        assert conversation["Turns"][2]["SentAnnotations"][0]["AnswerAnchor"]["Quote"] == QUOTE
        return json.loads(proc.stdout.strip().splitlines()[-1])

    try:
        verification = {}
        for width in (876, 520):
            for source in ("body", "table"):
                for theme in ("dark", "light"):
                    verification[f"{width}-{source}-{theme}"] = trial(probe, width, source, "candidate", theme=theme)
        report = {"verification": verification}
        print("PASS AppKit pointer/keyboard focus, wheel, viewport top, compacted neighbors, saved draft and anchor", flush=True)
        if args.baseline:
            archive = run / "history"
            archive.mkdir()
            subprocess.run(["tar", "-xf", "-", "-C", archive], input=subprocess.check_output(
                mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT), check=True)
            prior = build_button_probe(run, archive / SOURCE, "before")
            pairs = []
            for i in range(args.pairs + 1):
                keys = [("before", prior), ("candidate", probe)]
                pair = {label: {kind: trial(program, 876, kind, label, "measure") for kind in ("body", "table")}
                        for label, program in (keys if i % 2 == 0 else reversed(keys))}
                if i:
                    pairs.append(pair)
                print("Pair", i, flush=True)
            metrics = ("dispatchMs", "settledMs", "netHeapBytes", "visibleControls", "visibleViews")
            delta = {kind: {m: statistics.median(p["candidate"][kind][m] - p["before"][kind][m] for p in pairs)
                            for m in metrics} for kind in ("body", "table")}
            report.update(baseline=args.baseline, pairs=pairs, pairedMedianDelta=delta)
            print(json.dumps(delta))
        (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr, file=sys.stderr)
        raise


if __name__ == "__main__":
    main()
