#!/usr/bin/env python3
"""Replay the empty root and unsent branch geometry against both Mac builds."""
import argparse
import hashlib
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
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"

def seed(home):
    project = home / "Project"
    project.mkdir(parents=True)
    stamp = "2026-12-07T05:00:00Z"
    mark = "青岚文本锚点用于新开追问。"
    answer = "\n\n".join([f"用于定位的第 {i} 段。" for i in range(26)] + [mark] +
                           [f"另一段定位正文，共 {i} 行。" for i in range(26)])
    turn = dict(Id="answer", Question="测试", Answer=answer, CreatedAt=stamp, SentAt=stamp, AnsweredAt=stamp,
                Segments=[dict(Id="source", Kind="final", Text=answer, CreatedAt=stamp)])
    anchor = dict(TurnId="answer", SegmentId="source", Quote=mark, Offset=answer.index(mark), Length=len(mark), Revision="")
    book = dict(ActiveConversationId="empty", Conversations=[
        dict(Id="empty", Title="新对话", Draft="root-empty-draft", Turns=[]),
        dict(Id="source", Title="追问来源会话", Draft="source-original-draft", Turns=[turn]),
        dict(Id="text-branch", Title=mark, Draft="branch-text-retained", Turns=[], ParentConversationId="source", BranchAnchor=anchor,
             Entries=[dict(Id="origin-ref", Title="追问出处", AnswerAnchor=anchor, Selected=True, ReferenceSelected=True)])])
    database = home / "ai/projects" / (hashlib.sha256(str(project).upper().encode()).hexdigest().upper()+".json")
    database.parent.mkdir(parents=True)
    database.write_text(json.dumps(book, ensure_ascii=False))
    return project, database

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bridge", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--baseline")
    p.add_argument("--executable", type=Path)
    p.add_argument("--pairs", type=int, default=0)
    p.add_argument("--debug", action="store_true")
    p.add_argument("--record", action="store_true")
    a = p.parse_args()
    a.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(dir=a.output.resolve(), prefix="intro-"))
    print("Evidence:", out, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-Onone", "-j", "8") if a.debug else ("-O", "-j", "5")
    apps = {"candidate": a.executable.resolve() if a.executable else build(ROOT, out/"candidate", "Probe.swift", flags, foreground=False)}
    if a.baseline:
        src = out / "snapshot"
        src.mkdir()
        blob = subprocess.check_output(mac_history.archive(a.baseline, SOURCE), cwd=ROOT)
        subprocess.run(["tar","-xf","-","-C",src], input=blob, check=True)
        apps["baseline"] = build(src, out/"baseline", "Probe.swift", flags, foreground=False)
    for app in apps.values():
        fonts = app.parent.parent / "Resources/Assets/Fonts"
        fonts.mkdir(parents=True, exist_ok=True)
        source = ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf"
        if not (fonts / source.name).is_file():
            shutil.copy2(source, fonts)
    pairs = []
    for i in range(a.pairs+1):
        row = {}
        for mode,app in list(apps.items())[::(-1 if i%2 else 1)]:
            home = out / f"{i}-{mode}"
            project,database = seed(home)
            env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(a.bridge.resolve()))
            options = ["--record"] if mode == "baseline" or a.record else []
            r = subprocess.run([app,project,*options],env=env,text=True,capture_output=True,timeout=29)
            (home/"log.txt").write_text(r.stderr)
            if r.returncode:
                print(r.stderr, flush=True)
                r.check_returncode()
            row[mode] = json.loads(r.stdout)
            saved = json.loads(database.read_text())["Conversations"]
            assert [x.get("Draft") for x in saved] == ["root-empty-draft", "source-original-draft", "branch-text-retained"]
            assert len(saved[-1]["Entries"]) == 1
        if not i:
            (out/"geometry.json").write_text(json.dumps(row,indent=2)+"\n")
        else:
            pairs.append({k:v["measurement"] for k,v in row.items()})
        print("PASS intro", i, flush=True)
    if pairs:
        (out/"paired.json").write_text(json.dumps(pairs,indent=2)+"\n")

if __name__ == "__main__":
    main()
