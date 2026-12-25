#!/usr/bin/env python3
"""Replay the Windows reply-footer context menu in an isolated AppKit window."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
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
SOURCES = "src/TeXeed.Mac/Sources/TeXeedMac"
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE


def seed(work, *, citation=False, paint=False, cold_keys=False):
    fixture = json.loads((HERE / "fixture.json").read_text())
    project = work / "Project"
    project.mkdir(parents=True)
    home = work / "core"
    projects = home / "ai/projects"
    projects.mkdir(parents=True)
    time = fixture["time"]
    answered = (datetime.fromisoformat(time) + timedelta(seconds=fixture["answerDelaySeconds"])).isoformat()
    turns = []
    for row in fixture["turns"]:
        turn = dict(Id=row["id"], Prompt=row["prompt"], Question=row["prompt"], Answer=row["answer"], Incomplete=False,
                    CreatedAt=time, SentAt=time, AnsweredAt=answered, EndedAt=answered,
                    Segments=[dict(Id=row["segment"], Kind="final", Text=row["answer"], CreatedAt=time)])
        if reference := row.get("sentReference"):
            turn["SentAnnotations"] = [
                dict(Id=reference["id"], Number=reference["number"], Question=reference["question"], Title="AI 回答批注",
                     AnswerAnchor=dict(TurnId=reference["turn"], SegmentId=reference["segment"],
                                       Quote=reference["quote"], Offset=reference["pointerOffset"],
                                       Length=reference["length"], TextOffset=reference["textOffset"],
                                       Revision=reference["revision"], CapturedRevisionId=reference["capturedRevisionId"]))
            ]
        turns.append(turn)
    if paint:
        wide = "+".join(map(str, range(1, 41))) + "=820"
        answer = (turns[-1]["Answer"] + "\n\n"
                  "选区样文甲乙丙丁戊己庚辛。\n\n"
                  "这是位置参照，甲段选起，行末继续。  \n"
                  "普通第二行保留几字用于同字形比较。  \n"
                  "普通第三行到乙处结束，此后文字仍未选中。\n\n"
                  "公式首哨 $x^2+1$ 公式尾哨。\n\n"
                  "式前一句。\n\n$$E=mc^2\\label{selection-display}\\tag{7}$$\n\n式后一句。\n\n"
                  "[链接可见词](https://example.invalid/texeed)。\n\n"
                  "$$" + wide + "\\label{selection-overflow}\\tag{8}$$\n\n宽公式之后。")
        turns[-1]["Answer"] = answer
        turns[-1]["Segments"][0]["Text"] = answer
    if cold_keys:
        answer = turns[-1]["Answer"] + "\n\n表格按键样本。\n\n| 题注 | 说明 |\n| --- | --- |\n| 字样 | 保留表格选区。 |"
        turns[-1]["Answer"] = answer
        turns[-1]["Segments"][0]["Text"] = answer
    if citation:
        original = turns[-1]
        original_reference = original["SentAnnotations"][0]
        cite_only = dict(original, Id="context-citing-only", Prompt="", Question="",
                         SentAnnotations=[dict(original_reference, Id="context-citation-only")])
        cite_only["Segments"] = [dict(original["Segments"][0], Id="context-citing-only-body")]
        turns.append(cite_only)
    conversation = dict(Id="footer-fixture", Title="答复菜单", Draft="保留原稿", Permission=2, Turns=turns)
    identity = sha256(str(project).upper().encode()).hexdigest().upper()
    (projects / f"{identity}.json").write_text(json.dumps(dict(ActiveConversationId=conversation["Id"],
                                                               Conversations=[conversation]), ensure_ascii=False))
    return project, home


def trial(binary, work, bridge, baseline, citation, flags):
    project, home = seed(work, citation=citation, paint="--selection-paint" in flags, cold_keys="--cold-menu-keys" in flags)
    environment = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    args = [binary, project, *(["--baseline"] if baseline else []), *flags]
    result = subprocess.run(args, env=environment, capture_output=True, text=True, timeout=30)
    (work / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    observations = json.loads(result.stdout)
    if citation and not baseline:
        path, = (home / "ai/projects").glob("*.json")
        book = json.loads(path.read_text())
        bookmarks = book["Conversations"][0]["Bookmarks"]
        assert len(bookmarks) == 2, bookmarks
        for saved, segment in zip(bookmarks, ["@question:1", "@question:0"]):
            anchor = saved["Anchor"]
            assert (anchor["SegmentId"], anchor["Offset"], anchor["Length"], anchor["TextOffset"], anchor["Quote"]) == (
                segment, 18, 4, 11, "清晨开始"), saved
            assert anchor["Revision"] == "CD2EF796E6D1C487F421560E00FF7C0CC8FD31DDC08B5382C12FA34E047FC4D9", saved
            assert saved["ContextBefore"] == "1. 北岸的观察记录从", saved
            assert saved["ContextAfter"] == "，沿着河谷继续向东，经过两座桥和一段石阶，最后在山脚的旧路牌旁结", saved
        legacy_prompt = "请复核这段引文。"
        legacy = dict(Id="legacy-mac-prompt", Label="已有提问标签",
                      Anchor=dict(TurnId="context-citing", SegmentId="@question:0", Offset=1, TextOffset=1, Length=4,
                                  Quote="复核这段", Revision=sha256(legacy_prompt.encode()).hexdigest().upper()))
        book["Conversations"][0]["Bookmarks"] = [*bookmarks, legacy]
        path.write_text(json.dumps(book, ensure_ascii=False))
        reopened = subprocess.run([binary, project, "--reopen"], env=environment, capture_output=True, text=True, timeout=30)
        (work / "reopen.log").write_text(reopened.stdout + reopened.stderr)
        if reopened.returncode:
            raise RuntimeError(reopened.stdout + reopened.stderr)
        observations["saved"] = bookmarks
        observations["reopened"] = json.loads(reopened.stdout)
    return observations


def build_citation(root, destination):
    staged = destination / "staged"
    shutil.copytree(root / SOURCES, staged / SOURCES)
    file = staged / SOURCES / "AIWorkspaceView.swift"
    file.write_text(file.read_text().replace("NSPasteboard.general", "CitationProbePasteboard.board"))
    executable = BUILD(staged, destination, "CitationProbe.swift", foreground=False)
    fonts = executable.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    return executable


def build_reading_probe(root, destination, with_reading_font):
    executable = BUILD(root, destination, "Probe.swift", foreground=False)
    if with_reading_font:
        fonts = executable.parent.parent / "Resources/Assets/Fonts"
        fonts.mkdir(parents=True)
        shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    return executable


def verify_menu_typography(samples):
    reference_path = ROOT / "tests/performance-baselines/macos-ai-menu-typography-20261209/windows.json"
    reference = json.loads(reference_path.read_text())
    face = reference["glyphRun"]
    for menu, titles in reference["menus"].items():
        measured = {label["title"]: label for label in samples[menu]}
        for title, geometry in titles.items():
            current = measured[title]
            assert current["fontRuns"] and all(
                run["font"] == face["font"] and run["points"] == face["points"] for run in current["fontRuns"]
            ), (menu, title, current["fontRuns"])
            assert abs(current["baseline"] - geometry["baseline"]) < 0.05, (menu, title, current)
            assert abs(current["textOrigin"] - geometry["textOrigin"]) <= 0.5, (menu, title, current)
            for actual, expected, tolerance in zip(current["ink"], geometry["ink"], [0.5, 0.05, 0.12, 0.05]):
                assert abs(actual - expected) <= tolerance, (menu, title, current, geometry)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--before")
    parser.add_argument("--existing", type=Path)
    parser.add_argument("--pairs", default=1, type=int)
    parser.add_argument("--citation", action="store_true")
    parser.add_argument("--compare-composer", action="store_true",
                        help="compare the previous native composer menu and keep asserting the existing owned footer menu")
    parser.add_argument("--before-owned", action="store_true", help="run current owned-menu assertions on the reference build")
    parser.add_argument("--menu-typography", action="store_true", help="record and check menu glyph runs with the matching Windows font")
    parser.add_argument("--light", action="store_true", help="use the light reading theme")
    parser.add_argument("--menu-focus", action="store_true", help="record menu focus handoff on hover, navigation and Escape")
    parser.add_argument("--cold-menu-keys", action="store_true", help="measure the first key while the menu still has no hovered row")
    parser.add_argument("--foreground", action="store_true", help="temporarily activate the fixture window to measure key-window changes")
    parser.add_argument("--selection-scope", action="store_true", help="exercise separate question and answer selections and menu targets")
    parser.add_argument("--selection-paint", action="store_true", help="capture selected and unselected reading text and formulas")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="footer-"))
    print("Evidence:", work, flush=True)
    versions = {"candidate": ROOT}
    if args.before:
        versions["baseline"] = work / "previous"
    if args.existing:
        binaries = {name: args.existing / name / "MarkdownLiveProbe.app/Contents/MacOS/MarkdownLiveProbe"
                    for name in versions}
    else:
        if args.before:
            versions["baseline"].mkdir()
            source = subprocess.check_output(mac_history.archive(args.before, SOURCES), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", versions["baseline"]], input=source, check=True)
        with ThreadPoolExecutor(len(versions)) as build:
            tasks = {name: (build.submit(build_citation, path, work / name) if args.citation
                            else build.submit(build_reading_probe, path, work / name, args.selection_paint))
                     for name, path in versions.items()}
            binaries = {name: result.result() for name, result in tasks.items()}
    results = []
    flags = [flag for enabled, flag in [(args.compare_composer, "--compare-composer"), (args.before_owned, "--before-owned"),
                                        (args.menu_typography, "--menu-typography"), (args.light, "--light"),
                                        (args.menu_focus, "--menu-focus"), (args.foreground, "--foreground"),
                                        (args.cold_menu_keys, "--cold-menu-keys"),
                                        (args.selection_scope, "--selection-scope"), (args.selection_paint, "--selection-paint")] if enabled]
    for pair in range(args.pairs + (1 if args.before else 0)):
        order = list(versions) if pair % 2 else list(reversed(versions))
        results.append({name: trial(binaries[name], work / f"{pair:02}-{name}", args.bridge.resolve(),
                                    name == "baseline", args.citation, flags)
                        for name in order})
        print(f"PASS AppKit reply footer pair {pair + 1}", flush=True)
    (work / "native.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    if args.menu_typography:
        for pair in results:
            verify_menu_typography(pair["candidate"]["menuTypography"])
        print("PASS AppKit menu glyph outlines, origins and baselines", flush=True)


if __name__ == "__main__":
    main()
