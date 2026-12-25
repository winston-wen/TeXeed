#!/usr/bin/env python3
"""Exercise cross-turn equation snapshots in the actual AppKit history reader."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import re
import runpy
import shutil
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = ROOT / "tests/performance-fixtures/ai-history-equation/equations.json"
REFERENCE_SVG = ROOT / "tests/TeXeed.AppTests/Fixtures/eqref"
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
STAMP = "2026-12-06T00:00:00Z"


def save(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def seed(project, home, fixture, remove_target, live=False, qualified_draft=False, positioned_rails=False, focus_layout=None):
    origin_id = fixture["activeTurn"]
    first, second = fixture["single"], fixture["multi"]
    original = fixture["answerPrefix"] + "\n\n$$" + first + r"\label{example}$$"
    latest = original.replace("说明。", "说明。已校对。")

    def turn(identifier, question, text):
        return dict(Id=identifier, Question=question, Prompt=question, Answer=text,
                    CreatedAt=STAMP, SentAt=STAMP, AnsweredAt=STAMP)

    origin = turn(origin_id, "引用", original)
    origin["Segments"] = [dict(Id="body", Kind="final", Text=original, CreatedAt=STAMP)]
    origin["RevisionHistory"] = []
    for identity, text, caption, tex in (
        ("original", original, fixture["historicalCaption"], second),
        ("latest", latest, fixture["liveCaption"], first),
    ):
        captures = {}
        for key in ("2:eq:decode", "2:2", "2:eq-2"):
            saved_caption, saved_tex = caption, tex
            if identity == "original" and key == "2:eq:decode":
                saved_caption, saved_tex = "2:2", first
            captures[str(text.index(r"\eqref{" + key + "}"))] = dict(Reference=key, Caption=saved_caption, Source=saved_tex)
        captures[str(text.index(r"\eqref{66:1}"))] = dict(Reference="66:1", Caption="66:1 ?")
        captures[str(text.index(r"\eqref{40:example}"))] = dict(Reference="40:example", Caption="1", Source=first,
                                                               LocalOffset=text.index("$$"))
        origin["RevisionHistory"].append(dict(Id=identity, Author="ai", At=STAMP, Sources={"body": text},
            Rows=[dict(Id=f"body/{i}", SegmentId="body", Text=row, Level=0, Locked=i == 1, Links=[])
                  for i, row in enumerate(text.split("\n\n"))], EquationPreviews=captures))
    target = turn("target", "定义", "当前改过的目标\n\n$$x=42\\label{eq:decode}$$")
    target["Collapsed"] = True
    turns = ([] if remove_target else [target]) + [turn(f"middle-{i}", "隔开目标", "很远的正文") for i in range(37)] + [origin]
    if live:
        wide = 'w=' + '+'.join('a_{'+str(i)+'}' for i in range(1, 65))
        tall = r'\begin{aligned}'+r'\\'.join('a_{'+str(i)+'}&=x+y' for i in range(1, 22))+r'\end{aligned}'
        def display(tex, label):
            return '$$'+tex+r'\label{'+label+'}$$'
        body = '\n\n'.join((
            '本轮 \\eqref{one}，跨轮 \\eqref{1:two}，缺失 \\eqref{ghost}，宽式 \\eqref{wide}，高式 \\eqref{tall}。',
            '这是实际阅读滚动的起点。', *['中间段 %s' % i for i in range(30)], '# 目标正文', display(first, 'one'),
            display(wide, 'wide'), display(tall, 'tall'), *['目标之后 %s' % i for i in range(14)]))
        turns = [turn('target', '要保留原位的跨轮源', '# 跨轮目标\n\n'+display(second, 'two')), turn('origin', '预览核对', body)]
        turns[0]['Collapsed'] = True
    if qualified_draft or focus_layout:
        wide = '+'.join('a_{'+str(i)+'}' for i in range(1, 65))
        target_paragraphs = ['第一轮的原排版。', '$$w=' + wide + r'\label{eq:wide}$$']
        if positioned_rails:
            target_paragraphs += ['相邻的独立公式。', '$$v=' + wide + r'\label{eq:neighbor}$$']
        target_paragraphs += [f'在目标下面的第 {i} 段。' for i in range(1, 43)]
        target_source = '\n\n'.join(target_paragraphs)
        reference = r'远处的跨轮引用。保留普通正文选区，见公式 \eqref{1:eq:wide}。'
        if focus_layout == "table":
            reference = '远处的跨轮引用。\n\n| 题注 | 说明 |\n| --- | --- |\n|' + r' 字样 | 保留普通正文选区，见公式 \eqref{1:eq:wide}。 |'
        turns = [turn('target', '公开公式所在轮', target_source),
                 turn('other', '独立整理', '第二轮的原排版。'),
                 turn('reference', '晚些时候的引用', reference if focus_layout else r'远处的跨轮引用 \eqref{1:eq:wide}。')]
    notebook = dict(ActiveConversationId="root", Conversations=[dict(Id="root", Title="历史跨轮公式夹具",
                    Draft="这个草稿不受历史窗口影响", Turns=turns)])
    project.mkdir(parents=True)
    path = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    path.parent.mkdir(parents=True)
    save(path, notebook)
    math = home / "ai/math-svg"
    math.mkdir()
    for name, tex in (("aligned", second), ("single", first)):
        key = sha256(f"latex-svg-v1\nTrue\n{tex}".encode()).hexdigest().upper()
        shutil.copy2(REFERENCE_SVG / (name + ".svg"), math / (key + ".svg"))
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--before")
    parser.add_argument("--before-bridge", type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--before-probe", type=Path)
    parser.add_argument("--skip-live", action="store_true")
    parser.add_argument("--qualified-draft", action="store_true", help="Jump to a published equation with two open revision drafts")
    parser.add_argument("--positioned-rails", action="store_true", help="Scroll two formulas horizontally before the cross-turn jump")
    parser.add_argument("--equation-focus", action="store_true", help="Check real keyboard entry from the reader and a nested table")
    parser.add_argument("--observe-equation-focus", action="store_true", help="Record focus behavior before the change")
    parser.add_argument("--observe-qualified-draft", action="store_true", help="Record the old navigation behavior")
    parser.add_argument("--compare-popup-layout", action="store_true", help="Use a baseline with the old AppKit popover")
    parser.add_argument("--compare-number-size", action="store_true", help="Use a baseline with historical previews and an older number size")
    parser.add_argument("--baseline-number-font", action="store_true", help="Run the functional checks against an older number size")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-history-equation")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="snapshots-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    fixture = json.loads(FIXTURE.read_text())
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE

    def build_history(checkout, directory):
        dialog = (checkout / SOURCE / "AIRevisionHistoryDialog.swift").read_text()
        flags = ("-O", "-j", "4")
        if not (checkout / SOURCE / "AIEquationPreview.swift").exists():
            flags += ("-D", "TEXEED_HISTORY_LEGACY_POPOVER")
        if "init(page: AIRevisionHistoryPage, projectRoot:" not in dialog:
            flags += ("-D", "TEXEED_HISTORY_LEGACY_INIT")
        return build(checkout, directory, "Probe.swift", flags, foreground=False)

    candidate = args.probe or build_history(ROOT, run / "candidate")

    def replay(executable, bridge, name, *flags, remove_target=False):
        location = run / name
        project, home = (location / part for part in ("Project", "Core"))
        qualified = "--qualified-draft" in flags
        focus_layout = ("table" if "--table" in flags else "body") if "--equation-focus" in flags else None
        notebook = seed(project, home, fixture, remove_target, live="--live-surface" in flags, qualified_draft=qualified,
                        positioned_rails="--positioned-rails" in flags, focus_layout=focus_layout)
        initial = notebook.read_bytes()
        environment = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(location),
                           TEXEED_MAC_BRIDGE=str(bridge.resolve()))
        result = subprocess.run([executable.resolve(), project, FIXTURE, *flags], env=environment, timeout=45,
                                capture_output=True, text=True)
        (location / "probe.log").write_text(result.stdout + result.stderr, encoding="utf-8")
        if result.returncode:
            print(result.stderr, flush=True)
            result.check_returncode()
        after = notebook.read_bytes()
        if qualified:
            before_book, after_book = (json.loads(payload)["Conversations"][0] for payload in (initial, after))
            assert before_book["Draft"] == after_book["Draft"]
            for before_turn, after_turn in zip(before_book["Turns"], after_book["Turns"], strict=True):
                assert before_turn["Answer"] == after_turn["Answer"] and not after_turn.get("RevisionHistory")
            for first, text in zip(after_book["Turns"][:2], ("第一轮尚未提交的整理。", "第二轮尚未提交的整理。"), strict=True):
                assert first["UserRevisionDraft"]["Rows"][0]["Text"] == text
        elif "--live-surface" in flags or focus_layout:
            before_book, after_book = (json.loads(payload)["Conversations"][0] for payload in (initial, after))
            assert before_book["Draft"] == after_book["Draft"]
            old_turns, new_turns = before_book["Turns"], after_book["Turns"]
            assert len(old_turns) == len(new_turns)
            for before_turn, after_turn in zip(old_turns, new_turns):
                assert all(before_turn[key] == after_turn[key] for key in ("Id", "Question", "Prompt", "Answer"))
            if not focus_layout:
                assert old_turns[0]["Collapsed"] and not new_turns[0]["Collapsed"]
        else:
            assert after == initial
        return json.loads(result.stdout)

    def baseline_probe():
        if args.before_probe is not None:
            return args.before_probe
        checkout = run / "snapshot"
        checkout.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.before, str(SOURCE)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", checkout], input=archive, check=True)
        return build_history(checkout, run / "baseline")

    def compare_modes(modes, scenario_flags, observation_flag, fields):
        variants = [
            ("before", baseline_probe(), args.before_bridge or args.bridge, (observation_flag,)),
            ("candidate", candidate, args.bridge, ()),
        ]
        pairs = {mode: [] for mode in modes}
        for index in range(args.pairs + 1):
            for mode in pairs:
                pair = {
                    key: replay(binary, bridge, f"pair-{mode}-{index:02}-{key}",
                                *scenario_flags, f"--{mode}", *replay_flags)
                    for key, binary, bridge, replay_flags in variants[::(-1 if index % 2 else 1)]
                }
                if index:
                    pairs[mode].append(pair)
            print(f"Paired run {index}/{args.pairs}", flush=True)
        changes = {mode: {key: median(pair["candidate"][key] - pair["before"][key] for pair in samples)
                          for key in fields} for mode, samples in pairs.items()}
        save(run / "native.json", dict(before=args.before, platform=platform.mac_ver()[0], arch=platform.machine(),
                                      pairs=pairs, pairedMedians=changes))
        print(changes, flush=True)

    if args.equation_focus:
        focus_flags = ("--observe-equation-focus",) if args.observe_equation_focus else ()
        for mode in ("body", "table"):
            report = replay(candidate, args.bridge, mode, "--equation-focus", f"--{mode}", *focus_flags)
            save(run / f"focus-{mode}.json", report)
            print(mode, json.dumps(report, ensure_ascii=False), flush=True)
        if args.before:
            compare_modes(("body", "table"), ("--equation-focus",), "--observe-equation-focus",
                          ("backwardMs", "settledMs", "netHeapBytes", "visibleControls"))
        return

    if args.qualified_draft:
        flags = ('--observe-qualified-draft',) if args.observe_qualified_draft else ()
        rail_flags = ('--positioned-rails',) if args.positioned_rails else ()
        for mode in ('mouse', 'keyboard'):
            report = replay(candidate, args.bridge, mode, '--qualified-draft', f'--{mode}', *flags, *rail_flags)
            save(run / f'{mode}.json', report)
            print(mode, json.dumps(report, ensure_ascii=False), flush=True)
        if args.before:
            compare_modes(("mouse", "keyboard"), ("--qualified-draft", *rail_flags), "--observe-qualified-draft",
                          ("settledMs", "netHeapBytes", "visibleControls"))
        return

    font_flags = ("--baseline-number-font",) if args.baseline_number_font else ()
    functional = replay(candidate, args.bridge, "functional", *font_flags)
    save(run / "functional.json", functional)
    removed = replay(candidate, args.bridge, "removed-target", *font_flags, remove_target=True)
    assert removed["assetSize"] == functional["assetSize"] and removed["oldTeX"] == functional["oldTeX"]
    save(run / "removed-target.json", removed)
    print("PASS historical AppKit preview, frozen asset, cross/local double click, removed live target and version switch", flush=True)
    if not args.baseline_number_font and not args.skip_live:
        live = replay(candidate, args.bridge, "live", "--live-surface")
        vector = (run / "live" / "single-vector.pdf").read_bytes()
        live["pdfImageObjects"] = len(re.findall(rb"/Subtype\s*/Image\b", vector))
        assert live["pdfImageObjects"] == 0, "The native formula preview emitted a raster image"
        save(run / "live.json", live)
        print("PASS live AppKit equation ownership, geometry, independent rails, focus, dismiss and folded target", flush=True)
    if not args.before:
        return
    baseline = baseline_probe()
    before_flags = ("--baseline-number-font",) if args.compare_number_size else () if args.compare_popup_layout else ("--before",)
    variants = [("before", baseline, args.before_bridge or args.bridge, before_flags), ("candidate", candidate, args.bridge, font_flags)]
    pairs = []
    for index in range(args.pairs + 1):
        pair = {key: replay(binary, bridge, f"pair-{index:02}-{key}", "--measure", *flags)
                for key, binary, bridge, flags in variants[::(-1 if index % 2 else 1)]}
        if index:
            pairs.append(pair)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    fields = ("dispatchMilliseconds", "assetMilliseconds", "settledMilliseconds", "netLiveHeapBytes", "previewControls")
    changes = {key: median(pair["candidate"][key] - pair["before"][key] for pair in pairs) for key in fields}
    save(run / "native.json", dict(before=args.before, platform=platform.mac_ver()[0], arch=platform.machine(),
               fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(), pairs=pairs, pairedMedians=changes,
               bridgeComparison="Separate bridges" if args.before_bridge else "Same candidate bridge"))
    print(changes, flush=True)


if __name__ == "__main__":
    main()
