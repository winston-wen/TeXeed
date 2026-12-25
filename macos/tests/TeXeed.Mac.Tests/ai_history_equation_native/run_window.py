#!/usr/bin/env python3
"""Paired AppKit check for ownership, layout and focus of the revision history."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import runpy
import shutil
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def dump(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def seed(project, core, activation_order=False, lifecycle=False):
    versions = []
    for i, (identifier, author, marker) in enumerate((
        ("original", "ai", "原答标志 Original"),
        ("user", "user", "用户整理版本 User"),
        ("ai", "ai", "AI 最新版本 Latest"),
    )):
        date = f"2026-12-07T03:45:{8+i:02}Z"
        long_formula = "$$w=" + "+".join("a_{"+str(j)+"}" for j in range(1, 66)) + "$$"
        paragraphs = [marker, long_formula, *(f"历史第 {n} 段 · {identifier}，此段保留内容以核对滚动与版本。 " * 2 for n in range(1, 39))]
        text = "\n\n".join(paragraphs)
        versions.append(dict(Id=identifier, Author=author, At=date, Sources={"body": text},
                             Rows=[dict(Id=f"body/{n}", SegmentId="body", Text=p, Level=0, Locked=False, Links=[])
                                   for n, p in enumerate(paragraphs)]))
    date = versions[0]["At"]
    turn = dict(Id="history", Question="合成的历史窗口会话", Prompt="合成的历史窗口会话", CreatedAt=date, SentAt=date,
                AnsweredAt=date, Answer=versions[0]["Sources"]["body"], RevisionHistory=versions,
                Segments=[dict(Id="body", Kind="final", Text=versions[0]["Sources"]["body"], CreatedAt=date)])
    turns = [turn]
    if activation_order:
        turns.append(dict(Id="history-fast", Question="第二扇历史窗口", Prompt="第二扇历史窗口", Answer="第二轮已保存短答。",
                          CreatedAt=date, SentAt=date, AnsweredAt=date))
    project.mkdir(parents=True)
    file = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper()+".json")
    file.parent.mkdir(parents=True)
    conversations = [dict(Id="root", Title="历史窗口夹具", Draft="原有草稿", Turns=turns)]
    if lifecycle:
        conversations.append(dict(Id="secondary", Title="独立会话", Draft="另一份草稿", Turns=[
            dict(Id="secondary-turn", Question="切换后的会话", Answer="这里是独立会话的正文。",
                 CreatedAt=date, SentAt=date, AnsweredAt=date)]))
    dump(file, dict(ActiveConversationId="root", Conversations=conversations))
    return file


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before")
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--debug", action="store_true")
    parser.add_argument("--activation-order", action="store_true", help="Complete competing history loads out of request order")
    parser.add_argument("--observe-activation-order", action="store_true", help="Capture previous window order without asserting it")
    parser.add_argument("--activation-lifecycle", action="store_true", help="Check switching conversations and closing a pending history")
    parser.add_argument("--pairs", type=int, default=3)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.activation_lifecycle:
        args.activation_order = True
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="history-windows-"))
    print("Evidence:", run, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE

    def compile_tree(tree, location):
        flags = ("-Onone", "-j", "8") if args.debug else ("-O", "-j", "5")
        return build(tree, location, "WindowProbe.swift", flags, foreground=False)

    def replay(executable, name, *flags):
        location = run / name
        project, core = location / "Project", location / "Core"
        file = seed(project, core, args.activation_order, args.activation_lifecycle)
        before = file.read_bytes()
        env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(location),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        if args.activation_order:
            gate = location / "activation-gate"
            gate.mkdir()
            wrapper = gate / "bridge"
            shutil.copy2(HERE / "activation_gate.py", wrapper)
            wrapper.chmod(0o700)
            env.update(TEXEED_HISTORY_TEST_GATE=str(gate), TEXEED_HISTORY_TEST_BRIDGE=env["TEXEED_MAC_BRIDGE"],
                       TEXEED_MAC_BRIDGE=str(wrapper))
            flags = (*flags, "--activation-order")
            if args.observe_activation_order:
                flags = (*flags, "--observe-activation-order")
            if args.activation_lifecycle:
                flags = (*flags, "--activation-lifecycle")
        result = subprocess.run([executable.resolve(), project, *flags], env=env, capture_output=True, text=True, timeout=30)
        (location / "probe.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            print(result.stderr, flush=True)
            result.check_returncode()
        assert json.loads(before)["Conversations"][0]["Draft"] == json.loads(file.read_bytes())["Conversations"][0]["Draft"]
        return json.loads(result.stdout)

    binary = args.candidate or compile_tree(ROOT, run / "candidate")
    dump(run / "functional.json", replay(binary, "functional"))
    if args.activation_order:
        print("PASS AppKit history activation and focus restoration fixture", flush=True)
    else:
        print("PASS native history window geometry, explicit selection, menu focus and distinct modeless owners", flush=True)
    if not args.before:
        return
    old = args.baseline
    if old is None:
        tree = run / "before-tree"
        tree.mkdir()
        files = subprocess.check_output(mac_history.archive(args.before, str(SOURCE)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", tree], input=files, check=True)
        old = compile_tree(tree, run / "baseline")
    variants = [("before", old, "--before"), ("candidate", binary, "--measure")]
    samples = []
    for i in range(args.pairs + 1):
        result = {key: replay(executable, f"{key}-{i}", flag) for key, executable, flag in variants[::1 if i % 2 == 0 else -1]}
        if i:
            samples.append(result)
    keys = ("secondReadyMs", "windowsSettledMs", "netHeapBytes", "visibleControls") if args.activation_order else (
        "openDispatchMs", "openSettledMs", "netHeapBytes", "visibleControls")
    dump(run / "paired.json", {"before": args.before, "macOS": platform.mac_ver()[0], "machine": platform.machine(),
                                "pairs": samples, "pairedMedianDelta": {k: median(p["candidate"][k]-p["before"][k] for p in samples) for k in keys}})


if __name__ == "__main__":
    main()
