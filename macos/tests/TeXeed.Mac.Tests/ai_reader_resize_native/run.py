#!/usr/bin/env python3
"""Capture actual visible text across an AppKit grid drag, resize and search."""
import argparse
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
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
STAMP = "2026-12-07T04:00:00Z"
KUMA = ROOT / "tests/performance-fixtures/ai-reader-width/kuma.json"


def seed(project, core, variant):
    text = "单次读数先用适当的单位记录，再把结果连同有效位数写在同一条线上，并按测试次序读下去。"
    wide = "| 编号 | " + "要横向滚动的测量记录" * 14 + " |\n|---|---|\n| 1 | " + text * 2 + " |"
    formula = r"z^x=\operatorname{Rec}(w',c_x)"
    series = []
    marks = {6: "鹿，", 19: "鹤，", 29: "凤，"}
    for n in range(1, 33):
        series.extend((f"## 测量区 {n}", marks.get(n, "记录，") + text * 4))
        if variant == "mixed" and n in (5, 15, 27):
            series.extend((wide, "$$" + formula + "$$"))
    originals = ["\n\n".join(series), "柳，"+text, "竹，"+text]
    owners = ["原记录", "柏，继续记录", "松，换一组数据"]
    turns = []
    if variant == "kuma":
        windows = json.loads(KUMA.read_text())
        owners, originals = windows["questions"], windows["answers"]
    for i, (question, body) in enumerate(zip(owners, originals), 1):
        prompt = question if variant == "kuma" else f"第 {i} 轮问题 · "+question
        turns.append(dict(Id=f"turn-{i}", Question=prompt, Prompt=prompt, Answer=body, CreatedAt=STAMP,
                          SentAt=STAMP, AnsweredAt=STAMP, Segments=[dict(Id="final", Kind="final", Text=body, CreatedAt=STAMP)]))
    project.mkdir(parents=True)
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper()+".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps(dict(ActiveConversationId="root",
                                     Conversations=[dict(Id="root", Title="同一阅读位置", Draft="先不发送", Turns=turns)]),
                                ensure_ascii=False))
    if variant == "mixed":
        assets = core / "ai/math-svg"
        assets.mkdir()
        key = sha256(f"latex-svg-v1\nTrue\n{formula}".encode()).hexdigest().upper()
        shutil.copy2(ROOT / "tests/TeXeed.AppTests/Fixtures/eqref/single.svg", assets / (key+".svg"))
    return store


def verify(result, variant):
    captures = {item["phase"]: item for item in result["captures"]}

    def value(phase, key):
        return captures[phase][key]

    def point(phase, name, space):
        return next(p[space][1] for p in value(phase, "points") if p["name"] == name)

    def near(actual, expected, label, tolerance=0.5):
        if abs(actual - expected) > tolerance:
            raise AssertionError(f"{variant} {label}: {actual:.3f}, expected {expected:.3f}")

    mid, tail = ("鹤字", "燕字") if variant == "kuma" else ("凤，", "凤，")
    start = value("grid-before", "offset")
    wheel_start = value("grid-wheel-before", "offset")
    for phase in ("grid-narrow-settled", "grid-restore-settled"):
        near(value(phase, "offset"), start, phase)
    near(point("grid-restore-settled", mid, "viewport"), point("grid-before", mid, "viewport"), "midpoint return")
    assert len(result["capturedWheelDeltas"]) == 2
    for movement in result["capturedWheelDeltas"]:
        near(movement, 0, "wheel with splitter held")
    near(value("grid-wheel-settled", "offset"), wheel_start, "offset after capture release")
    near(result["wheelDelta"], 48, "released 48-point wheel")
    near(value("grid-wheel-restore-settled", "offset"), wheel_start + 48, "offset after drag with wheel")
    near(point("grid-wheel-restore-settled", tail, "viewport"),
         point("grid-wheel-before", tail, "viewport") - 48, "tail return with wheel")
    screen = point("search-before", tail, "screen")
    for phase in ("search-open", "search-open-settled", "search-close", "search-close-settled"):
        near(point(phase, tail, "screen"), screen, phase)
    near(value("search-before", "viewportSize")[1] - value("search-open-settled", "viewportSize")[1],
         38.25, "search row height")
    near(value("window-narrow-settled", "offset"), value("search-before", "offset"), "window reflow")
    near(point("window-restore-settled", tail, "screen"), screen, "window shrink/restore")
    if variant == "kuma":
        # The common fixture's reader-relative WPF line positions were measured on KUMA at 200%.
        near(point("grid-narrow-settled", mid, "viewport"), 2104.27, "KUMA narrow mid")
        near(point("grid-wheel-settled", tail, "viewport"), 2417.81, "KUMA narrow tail")
        near(point("grid-restore-move-8", mid, "viewport"), 191.66, "KUMA before releasing restored split")
        near(point("grid-wheel-restore-settled", tail, "viewport"), 63.43, "KUMA restored tail")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--executable", type=Path)
    parser.add_argument("--ref")
    parser.add_argument("--debug", action="store_true")
    parser.add_argument("--verify", action="store_true", help="assert Windows reading behavior instead of only recording")
    parser.add_argument("--matching-footer", action="store_true", help="Use the Windows 0.6.29 KUMA profile and model captions")
    parser.add_argument("--verify-footer", action="store_true", help="Assert the measured Windows narrow footer and reference row")
    parser.add_argument("--variant", choices=("plain", "mixed", "kuma"), action="append")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.verify_footer and not args.matching_footer:
        parser.error("--verify-footer requires --matching-footer")
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="reader-resize-"))
    print("Evidence:", out, flush=True)
    executable = args.executable
    if executable is None:
        source_root = ROOT
        if args.ref:
            source_root = out / "snapshot"
            source_root.mkdir()
            snapshot = subprocess.check_output(mac_history.archive(args.ref, str(SOURCE)), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", source_root], input=snapshot, check=True)
        build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
        build.__globals__["HERE"] = HERE
        executable = build(source_root, out / "executable", "Probe.swift",
                           ("-Onone", "-j", "8") if args.debug else ("-O", "-j", "5"), foreground=False)
        fonts = executable.parent.parent / "Resources/Assets/Fonts"
        fonts.mkdir(parents=True)
        shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    for variant in args.variant or ("plain", "mixed", "kuma"):
        home = out / variant
        project, core = home / "Project", home / "Core"
        store = seed(project, core, variant)
        draft = json.loads(store.read_bytes())["Conversations"][0]["Draft"]
        environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core),
                           TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), TEXEED_RESIZE_FIXTURE=variant)
        if args.matching_footer and variant == "kuma":
            environment["TEXEED_MATCHING_FOOTER"] = "1"
            font_directory = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
            if font_directory.is_dir():
                font_link = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
                font_link.parent.mkdir(parents=True)
                font_link.symlink_to(font_directory, target_is_directory=True)
        result = subprocess.run([executable.resolve(), project], env=environment,
                                capture_output=True, text=True, timeout=28)
        (home / "run.log").write_text(result.stderr+result.stdout)
        if result.returncode:
            print(result.stderr, flush=True)
            result.check_returncode()
        assert json.loads(store.read_bytes())["Conversations"][0]["Draft"] == draft
        captures = json.loads(result.stdout)
        (out / (variant + ".json")).write_text(json.dumps(captures, indent=2, ensure_ascii=False)+"\n")
        if args.verify:
            verify(captures, variant)
        if args.verify_footer and variant == "kuma":
            states = {state["phase"]: state for state in captures["captures"]}
            before, narrow, restored = (states[phase] for phase in ("grid-before", "grid-narrow-settled", "grid-restore-settled"))
            for state in (before, narrow, restored):
                assert abs(state["footerHeight"] - 39) <= 0.5, state["footerControls"]
                assert abs(state["viewportSize"][1] - 413.71) <= 0.5, state["viewportSize"]
            found = {control["label"]: control for control in narrow["footerControls"]}
            assert found["当前工作区"]["value"] == "GPT", found
            attachments = next(control for control in found.values() if control["value"] == "附件 · 0")
            assert abs(attachments["visibleWidth"] - attachments["frame"][2]) <= 0.5, found
            reference = ROOT / "tests/performance-baselines/macos-ai-reader-width-20261209/kuma.json"
            windows = json.loads(reference.read_text())["panelFooterAt520DIP"]
            labels = ("添加圈点与对话操作", "会话权限", "引用 · 0", "附件 · 0", "上下文使用百分比",
                      "当前工作区", "AI 对话模型", "AI 推理强度", "发送")
            for label, target in zip(labels, windows, strict=True):
                actual = found[label]["frame"]
                if label in ("引用 · 0", "附件 · 0"):
                    x = 27 if label == "引用 · 0" else 27 + found["引用 · 0"]["frame"][2] + 6
                    target = {"frame": [x, target["frame"][1] - 112, *target["frame"][2:]]}
                assert max(abs(a - b) for a, b in zip(actual, target["frame"], strict=True)) <= 0.5, (label, actual, target)
        print(f"PASS captures: {variant}", flush=True)


if __name__ == "__main__":
    main()
