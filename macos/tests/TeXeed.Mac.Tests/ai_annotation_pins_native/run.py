#!/usr/bin/env python3
"""Reopen two existing answer annotations in the real AppKit reader."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")

QUESTION = "需要批注哪一处？"
ANSWER = "我们选中这句话，写下批注。\n\n第二行也需要批注。"
DRAFT = "主输入框未提交的内容"
FIRST = "我们选中"
SECOND = "第二行也"


def build(root, directory, multi=False):
    sources = directory / "sources"
    shutil.copytree(root / SOURCES, sources)
    delegate = sources / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    editor = sources / "AIConversationDialogs.swift"
    text = editor.read_text()
    start = text.index("override func viewDidAppear()", text.index("final class AIAnnotationEditor"))
    start = text.index("super.viewDidAppear()", start)
    editor.write_text(text[:start] + "view.window?.alphaValue = 0\n        " + text[start:])
    binary = directory / "probe"
    subprocess.run(["swiftc", "-O", "-j", "6", "-swift-version", "5", "-parse-as-library",
                    *(["-D", "MULTI_PINS"] if multi else []),
                    *(["-D", "NARROW_HOST"] if root == REPO else []), *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=180)
    return binary


def seed(directory, bridge, multi=False, notes=False):
    project = directory / "Project"
    project.mkdir(parents=True)
    home = directory / "core"
    notebooks = home / "ai/projects"
    notebooks.mkdir(parents=True)
    stamp = "1970-01-01T00:00:00Z"
    conversation_id = "annotation-focus"

    def turn(identity, question, answer):
        return dict(Id=identity, Prompt=question, Question=question, Answer=answer, SentAt=stamp, CreatedAt=stamp,
                    AnsweredAt=stamp, EndedAt=stamp, Incomplete=False,
                    Segments=[dict(Id=identity + "-answer", Kind="final", Text=answer, CreatedAt=stamp)])

    context = "\n\n".join(f"第{index + 1}段视区对照正文。" for index in range(40))
    conversation = dict(Id=conversation_id, Title="原位批注对照", Draft=DRAFT, Permission=2,
                        Turns=[turn("pin-fixture", QUESTION, ANSWER), turn("scroll-witness", "滚动位置校验", context)])
    name = sha256(str(project).upper().encode()).hexdigest().upper() + ".json"
    notebook = notebooks / name
    sessions = [conversation]
    if multi:
        sessions.append(dict(Id="target", Title="第五个会话", Draft="另一份草稿", Permission=2, Turns=[]))
    notebook.write_text(json.dumps(dict(ActiveConversationId=conversation_id, Conversations=sessions), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))

    def call(command, **fields):
        request = dict(command=command, root=str(project), conversationId=conversation_id, **fields)
        raw = subprocess.check_output([bridge], input=json.dumps(request, ensure_ascii=False), text=True, env=env, timeout=15)
        reply = json.loads(raw.splitlines()[-1])
        if not reply["ok"]:
            raise RuntimeError(reply["error"])
        return reply["result"]

    state = call("aiNotebook")["conversations"][0]
    turn_id = state["turns"][0]["id"]
    segment = state["turns"][0]["segments"][0]
    for index, (quote, text) in enumerate([(FIRST, "原批注一"), (SECOND, "原批注二")]):
        if notes and not index:
            text += "甲" * 145 + "👩‍💻末尾"
        selection = dict(turnId=turn_id, segmentId=segment["id"], offset=ANSWER.index(quote), length=len(quote),
                         quote=quote, revision=segment["revision"])
        updated = call("aiAnnotationAdd", annotation=dict(kind="answer", answer=selection), text=text)
        references = updated["conversations"][0]["references"]
        assert len(references) == index + 1 and references[index]["readingNumber"] == index + 1
    return project, env


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--compare", metavar="REVISION")
    parser.add_argument("--compare-menus", action="store_true", help="Measure creation of forty five-target menus")
    parser.add_argument("--same-popup", action="store_true")
    parser.add_argument("--same-pins", action="store_true", help="Compare the same reading pins against the previous popup presenter")
    parser.add_argument("--candidate-binary", type=Path, help="Reuse a matching probe for repeated measurements")
    parser.add_argument("--baseline-binary", type=Path, help="Reuse a probe built for --compare")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/annotation-pins")
    args = parser.parse_args()
    if args.baseline_binary and not args.compare:
        parser.error("--baseline-binary requires --compare")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="pins-"))
    print(f"Evidence: {run}", flush=True)
    binaries = []
    if args.compare:
        if args.baseline_binary:
            before = args.baseline_binary
        else:
            checkout = run / "baseline"
            checkout.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.compare, str(SOURCES)), cwd=REPO)
            subprocess.run(["tar", "-x", "-C", checkout], input=archive, check=True)
            before = build(checkout, run / "before", multi=args.compare_menus)
        binaries.append(("before", before))
    binaries.append(("candidate", args.candidate_binary or build(REPO, run / "candidate", multi=True)))
    if not args.compare_menus:
        project, env = seed(run / "notes", args.bridge.resolve(), notes=True)
        subprocess.run([binaries[-1][1], project, "--notes"], env=env, timeout=30, check=True)
        project, env = seed(run / "multi", args.bridge.resolve(), multi=True)
        subprocess.run([binaries[-1][1], project, "--multi"], env=env, timeout=30, check=True)
    if not args.compare_menus:
        project, env = seed(run / "narrow", args.bridge.resolve())
        subprocess.run([binaries[-1][1], project, "--narrow", "--focus"], env=env, timeout=40, check=True)
    samples = {"beforeRevision": args.compare, "warmupPairs": int(bool(args.compare)),
               "before": [], "candidate": []}
    warmup = int(bool(args.compare))
    for index in range(args.samples + warmup):
        for label, probe in binaries if index % 2 == 0 else reversed(binaries):
            folder = run / f"{label}-warmup" if index < warmup else run / f"{label}-{index + 1 - warmup}"
            project, env = seed(folder, args.bridge.resolve(), multi=args.compare_menus)
            flags = ["--presentation-before" if args.same_pins else "--before"] if label == "before" and not args.same_popup else []
            if label == "before" and args.same_popup:
                flags.append("--before-resize-fix")
            if args.compare_menus:
                flags = ["--multi"] + (["--previous-menu"] if label == "before" else [])
            result = subprocess.run([probe, project, *flags], env=env, capture_output=True, text=True, timeout=30)
            (folder / "run.log").write_text(result.stdout + result.stderr)
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
            sample = json.loads(result.stdout)
            if index >= warmup:
                samples[label].append(sample)
    (run / "native.json").write_text(json.dumps(samples, indent=2, ensure_ascii=False) + "\n")
    print("PASS multiple annotation targets" if args.compare_menus else "PASS direct annotation reopen, focus, shortcut, insertion at end and saved drafts")


if __name__ == "__main__":
    main()
