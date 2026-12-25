#!/usr/bin/env python3
"""Replay native AI context menus in disposable AppKit windows."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE
SOURCES = "src/TeXeed.Mac/Sources/TeXeedMac"


def seed(directory, actions, keyboard_context=False, table_copy=False, rich_table_copy=False, menu_key=False):
    project = directory / "Project"
    project.mkdir(parents=True)
    home = directory / "core"
    projects = home / "ai/projects"
    projects.mkdir(parents=True)
    stamp = "1970-01-01T00:00:00Z"
    formatted = "前述。\n\n$$E=mc^2\\label{energy}\\tag{6}$$\n\n后述。"
    waiting = "等待答题的普通回答正文。"
    completed = waiting + "\n\n另一个可复制的段落。" if menu_key else waiting
    field = "{{textarea:clarification}}"
    def segment(identity, answer):
        return dict(Id=identity, Kind="final", Text=answer, CreatedAt=stamp)
    def turn(identity, question, answer, segments=None, **fields):
        return dict(Id=identity, Prompt=question, Question=question, Answer=answer,
                    SentAt=stamp, CreatedAt=stamp, Incomplete=False,
                    Segments=segments or [segment(identity + "-answer", answer)], **fields)
    conversation = dict(Id="context-fixture", Title="右键对照", Draft="等待中的本地草稿" if actions else "原会话未发送草稿", Permission=2,
                        Turns=[turn("formula", "公式右键夹具", formatted, AnsweredAt=stamp, EndedAt=stamp),
                               turn("completed-plain", "同文已完成夹具", completed, AnsweredAt=stamp, EndedAt=stamp),
                               turn("waiting", "等待答题夹具", waiting + "\n\n" + field,
                                    segments=[segment("waiting-body", waiting), segment("waiting-form", field)],
                                    EndReason="input", PendingInputSegmentIds=["waiting-form"],
                                    texeedFormProtocolVersion=1, texeedFormDraftV1={"textarea:clarification": "未确认答案"} if actions else {})])
    if keyboard_context:
        reference = dict(Id="keyboard-citation", Number=1, Title="AI 回答批注", Question="核对已发送引文",
                         AnswerAnchor=dict(TurnId="completed-plain", SegmentId="completed-plain-answer",
                                           Quote=waiting, Offset=0, TextOffset=0, Length=len(waiting),
                                           Revision=sha256(completed.encode()).hexdigest().upper()))
        conversation["Turns"].insert(2, turn("keyboard-table", "键盘表格夹具", "| 标题 | 右栏 |\n| --- | --- |\n| 左栏文字 | 右栏词句 |",
                                             AnsweredAt=stamp, EndedAt=stamp, SentAnnotations=[] if menu_key else [reference]))
    if table_copy or rich_table_copy:
        fields = {}
        if rich_table_copy:
            markdown = ("| A | B | C | D |\n|---|---|---|---|\n| 甲 | $x+2$ | | 约 {{text:fieldCopy}}（输出） |\n"
                        "| 乙 | | | {{checkbox:fieldCheck:勾选确认}} |\n| 丙 | | | |")
            fields = dict(texeedFormProtocolVersion=1, texeedFormDraftV1={
                "text:fieldCopy": "留在练习里的答案", "checkbox:fieldCheck": "true"})
            cache = home / "ai/math-svg"
            cache.mkdir()
            key = sha256(b"latex-svg-v1\nFalse\nx+2").hexdigest().upper()
            shutil.copyfile(ROOT / "tests/TeXeed.AppTests/Fixtures/eqref/single.svg", cache / (key + ".svg"))
        else:
            markdown = "| A | B |\n|---|---|\n| 甲 | 乙 |"
        table = "表前句。\n\n" + markdown + "\n\n表后句。"
        conversation["Turns"].insert(2, turn("keyboard-table", "表格复制夹具", table, AnsweredAt=stamp, EndedAt=stamp, **fields))
    name = sha256(str(project).upper().encode()).hexdigest().upper() + ".json"
    (projects / name).write_text(json.dumps(dict(ActiveConversationId=conversation["Id"], Conversations=[conversation]),
                                            ensure_ascii=False))
    return project, home


def run(executable, work, bridge, baseline, actions, baseline_glyph, number_performance=False, keyboard_context=False,
        keyboard_actions=False, table_copy=False, rich_table_copy=False, menu_key=False, shift_control=False):
    project, home = seed(work, actions, keyboard_context, table_copy, rich_table_copy, menu_key)
    environment = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    flags = ["--baseline"] if baseline else []
    if baseline and baseline_glyph:
        flags.append("--baseline-glyph")
    if actions and not baseline:
        flags.append("--actions")
    if number_performance:
        flags.append("--number-performance")
    if keyboard_context:
        flags.append("--keyboard-context")
    if keyboard_actions:
        flags.append("--keyboard-actions")
    if menu_key:
        flags.append("--menu-key")
    if shift_control:
        flags.append("--shift-control")
    if table_copy:
        flags.append("--table-copy")
    if rich_table_copy:
        flags.append("--rich-table-copy")
    replay = subprocess.run([executable.resolve(), project, *flags], env=environment, text=True, capture_output=True, timeout=25)
    (work / "native.log").write_text(replay.stdout + replay.stderr)
    if replay.returncode:
        raise RuntimeError(replay.stdout + replay.stderr)
    return json.loads(replay.stdout)


def verify_bridge_guards(work, bridge):
    project, home = seed(work, actions=True)
    environment = dict(os.environ, TEXEED_HOME=str(home))

    def call(command, **options):
        request = dict(command=command, root=str(project), conversationId="context-fixture", **options)
        replay = subprocess.run([bridge], input=json.dumps(request), env=environment, text=True, capture_output=True,
                                check=True, timeout=15)
        return json.loads(replay.stdout.splitlines()[-1])

    revision = call("aiRevision", turnId="waiting")
    assert not revision["ok"] and "再整理" in revision["error"], revision
    response = call("aiNotebook")
    turn = response["result"]["conversations"][0]["turns"][-1]
    part = turn["segments"][0]
    selection = dict(turnId=turn["id"], segmentId=part["id"], offset=0, length=4, quote="等待答题",
                     revision=part["revision"])
    stale = call("aiBookmarkAdd", text="隔离验证", answerSelection=selection | dict(revision="0" * 64))
    assert not stale["ok"] and "重新选择" in stale["error"], stale

    path, = (home / "ai/projects").glob("*.json")
    notebook = json.loads(path.read_text())
    owner = notebook["Conversations"][0]["Turns"][-1]
    # Shared loading converts the old input-resuming value into a stopped attempt.
    owner.update(Incomplete=True, EndReason="input-resuming")
    path.write_text(json.dumps(notebook, ensure_ascii=False))
    recovered = call("aiBookmarkAdd", text="旧中止轮", answerSelection=selection)
    assert recovered["ok"], recovered
    saved = recovered["result"]["conversations"][0]
    assert saved["turns"][-1]["endReason"] == "program" and saved["bookmarks"][-1]["anchor"]["quote"] == selection["quote"]

    owner.update(EndReason="program", EndedAt=None, InputAttemptId="isolated-active-attempt")
    path.write_text(json.dumps(notebook, ensure_ascii=False))
    live = call("aiBookmarkAdd", text="隔离验证", answerSelection=selection)
    assert not live["ok"] and "已保存" in live["error"], live
    checks = dict(revision=revision, stale=stale, recoveredStop=True, live=live)
    (work / "guards.json").write_text(json.dumps(checks, ensure_ascii=False) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--before")
    parser.add_argument("--before-bridge", type=Path)
    parser.add_argument("--number-performance", action="store_true")
    parser.add_argument("--keyboard-context", action="store_true")
    parser.add_argument("--menu-key", action="store_true", help="exercise the Menu key through the current owned menus")
    parser.add_argument("--shift-control", action="store_true", help="repeat the same owned menu sequence using Shift+F10")
    parser.add_argument("--keyboard-actions", action="store_true")
    tables = parser.add_mutually_exclusive_group()
    tables.add_argument("--table-copy", action="store_true")
    tables.add_argument("--rich-table-copy", action="store_true")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--pairs", type=int, default=1)
    parser.add_argument("--existing", type=Path)
    parser.add_argument("--actions", action="store_true", help="Save a waiting-turn annotation, bookmark and follow-up")
    parser.add_argument("--baseline-glyph", action="store_true", help="Use the formula glyph for the first historical popup")
    args = parser.parse_args()
    if args.shift_control:
        args.menu_key = True
    if args.menu_key:
        args.keyboard_context = True
    if args.number_performance and (not args.before or args.actions):
        parser.error("--number-performance compares two versions outside the action replay")
    if args.keyboard_actions and (not args.keyboard_context or args.before):
        parser.error("--keyboard-actions runs on a single candidate with --keyboard-context")
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="menus-", dir=args.output.resolve()))
    print("Evidence:", work, flush=True)
    if args.existing:
        binaries = {"candidate": args.existing / "build-candidate/MarkdownLiveProbe.app/Contents/MacOS/MarkdownLiveProbe"}
        if args.before:
            binaries["baseline"] = args.existing / "build-baseline/MarkdownLiveProbe.app/Contents/MacOS/MarkdownLiveProbe"
    else:
        snapshots = {"candidate": ROOT}
        if args.before:
            previous = work / "previous"
            previous.mkdir()
            source = subprocess.check_output(mac_history.archive(args.before, SOURCES), cwd=ROOT)
            subprocess.run(["tar", "-x", "-C", previous], input=source, check=True)
            snapshots["baseline"] = previous
        with ThreadPoolExecutor(len(snapshots)) as pool:
            flags = ("-O",) if args.table_copy else ()
            builds = {key: pool.submit(BUILD, snapshot, work / ("build-" + key), "Probe.swift", flags, foreground=False)
                      for key, snapshot in snapshots.items()}
            binaries = {key: future.result() for key, future in builds.items()}
    if args.build_only:
        return
    pairs = []
    for index in range(args.pairs + (1 if args.before else 0)):
        order = list(binaries) if index % 2 else list(reversed(binaries))
        pairs.append({key: run(binaries[key], work / f"{index:02}-{key}",
                               (args.before_bridge if key == "baseline" and args.before_bridge else args.bridge).resolve(),
                               key == "baseline", args.actions, args.baseline_glyph, args.number_performance,
                               args.keyboard_context, args.keyboard_actions, args.table_copy, args.rich_table_copy,
                               args.menu_key, args.shift_control)
                      for key in order})
        print(f"PASS AppKit context menus, pair {index + 1}", flush=True)
    if args.actions:
        verify_bridge_guards(work / "bridge-guards", args.bridge.resolve())
        print("PASS waiting revision, stale source and active generation guards", flush=True)
    (work / "native.json").write_text(json.dumps(pairs, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
