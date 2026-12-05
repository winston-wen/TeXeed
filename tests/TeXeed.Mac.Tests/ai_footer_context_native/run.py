#!/usr/bin/env python3
"""Replay the Windows reply-footer context menu in an isolated AppKit window."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = "src/TeXeed.Mac/Sources/TeXeedMac"
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE


def seed(work):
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
    conversation = dict(Id="footer-fixture", Title="答复菜单", Draft="保留原稿", Permission=2, Turns=turns)
    identity = sha256(str(project).upper().encode()).hexdigest().upper()
    (projects / f"{identity}.json").write_text(json.dumps(dict(ActiveConversationId=conversation["Id"],
                                                               Conversations=[conversation]), ensure_ascii=False))
    return project, home


def trial(binary, work, bridge, baseline):
    project, home = seed(work)
    environment = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    args = [binary, project, *(["--baseline"] if baseline else [])]
    result = subprocess.run(args, env=environment, capture_output=True, text=True, timeout=30)
    (work / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--before")
    parser.add_argument("--existing", type=Path)
    parser.add_argument("--pairs", default=1, type=int)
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
            source = subprocess.check_output(["git", "archive", args.before, SOURCES], cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", versions["baseline"]], input=source, check=True)
        with ThreadPoolExecutor(len(versions)) as build:
            tasks = {name: build.submit(BUILD, path, work / name, "Probe.swift", foreground=False)
                     for name, path in versions.items()}
            binaries = {name: result.result() for name, result in tasks.items()}
    results = []
    for pair in range(args.pairs + (1 if args.before else 0)):
        order = list(versions) if pair % 2 else list(reversed(versions))
        results.append({name: trial(binaries[name], work / f"{pair:02}-{name}", args.bridge.resolve(), name == "baseline")
                        for name in order})
        print(f"PASS AppKit reply footer pair {pair + 1}", flush=True)
    (work / "native.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
