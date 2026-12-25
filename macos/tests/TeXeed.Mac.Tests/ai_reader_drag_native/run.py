#!/usr/bin/env python3
"""Replay AppKit's actual pointer dispatcher on a persisted synthetic AI chat."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE


def seed(work):
    project = work / "Project"
    art = project / "assets"
    art.mkdir(parents=True)
    bridge_home = work / "Core"
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}fixture\\end{document}\n")
    png = runpy.run_path(str(HERE.parent / "ai_answer_image_native/run.py"))["png"]
    (art / "sample.png").write_bytes(png(96, 80, ("886699",) * 4))
    stamp = "2026-12-08T02:00:00Z"
    columns = range(13)
    def row(cells):
        return "| " + " | ".join(cells) + " |"
    table = "\n".join([
        row(f"宽表字段 {i}" for i in columns), row("---" for i in columns),
        row(f"本列可见文字 {i} 及辅助说明" for i in columns)
    ])
    long_formula = json.loads((ROOT / "tests/performance-fixtures/ai-display-formula-layout.json").read_text())["longTeX"]
    answer = "\n\n".join([
        "普通正文标杆。", table, *(f"两区之间 {i}。" for i in range(14)),
        "公式前标杆。", f"$${long_formula}$$", "公式后标杆。",
        *(f"中间段 {i}。" for i in range(14)), "图像前标杆。", "![测试图](assets/sample.png)",
        *(f"图像下方 {i}。" for i in range(24))
    ])
    turns = [dict(Id=f"before-{i}", Question=f"第 {i} 轮", Answer="用作定位的上下文。",
                  SentAt=stamp, AnsweredAt=stamp,
                  Segments=[dict(Id=f"s-{i}", Kind="final", Text="用作定位的上下文。", CreatedAt=stamp)]) for i in range(1, 23)]
    turns.append(dict(Id="managed", Question="测试各滚动区", Answer=answer, SentAt=stamp, AnsweredAt=stamp,
                      Segments=[dict(Id="content", Kind="final", Text=answer, CreatedAt=stamp)]))
    store = bridge_home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps(dict(ActiveConversationId="drag", Conversations=[
        dict(Id="drag", Title="滚动夹具", Draft="保留双键拖动前的草稿", Turns=turns)
    ]), ensure_ascii=False))
    return project, bridge_home


def compile_probe(work, before=None):
    if before:
        snapshot = work / "snapshot"
        snapshot.mkdir(parents=True)
        data = subprocess.check_output(mac_history.archive(before, SOURCE), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", snapshot], input=data, check=True)
    else:
        snapshot = ROOT
    return BUILD(snapshot, work / "binary", "Probe.swift", ("-O", "-j", "5"), foreground=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--before")
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-reader-drag")
    args = parser.parse_args()
    if args.pairs and not args.before:
        parser.error("--pairs requires --before")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="drag-", dir=args.output.resolve()))
    print(run, flush=True)
    candidate = args.binary or compile_probe(run / "candidate")
    def replay(binary, name, baseline=False):
        work = run / name
        root, core = seed(work)
        env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(work), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        result = subprocess.run([str(binary.resolve()), str(root), *(["--baseline"] if baseline else [])],
                                env=env, text=True, capture_output=True, timeout=60)
        (work / "probe.stderr").write_text(result.stderr)
        (work / "probe.json").write_text(result.stdout)
        if result.returncode:
            print(result.stderr, flush=True)
        result.check_returncode()
        return json.loads(result.stdout)

    if not args.pairs:
        replay(candidate, "candidate-functional")
        return
    baseline = args.baseline_binary or compile_probe(run / "baseline", args.before)
    rows = []
    for i in range(args.pairs + 1):
        order = [("before", baseline), ("candidate", candidate)]
        for variant, binary in order[::(1 if i % 2 == 0 else -1)]:
            result = replay(binary, f"{i}-{variant}", variant == "before")
            if i:
                rows.append(dict(result, variant=variant, pair=i))
    metrics = ("dragMilliseconds", "settledMilliseconds", "netLiveHeapBytes", "visibleViews", "visibleControls")
    medians = {variant: {key: median(row[key] for row in rows if row["variant"] == variant) for key in metrics}
               for variant in ("before", "candidate")}
    (run / "pairs.json").write_text(json.dumps(dict(baseline=args.before, samples=rows, medians=medians),
                                              ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
