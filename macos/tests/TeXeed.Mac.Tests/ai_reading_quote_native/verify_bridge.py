#!/usr/bin/env python3
"""Verify quote source offsets without opening the editor."""
import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE=Path(__file__).resolve().parent
helpers=runpy.run_path(str(HERE.parent/"ai_history_bridge.py"))
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument("bridge",type=Path)
args=parser.parse_args()

def read(source):
    with tempfile.TemporaryDirectory() as directory:
        d=Path(directory).resolve()
        root=d/"project"
        conversation=helpers["conversation"]("root","引用区语法",hour=1,question="fixture",answer=source,draft="原草稿")
        path=helpers["seed"](d/"core",root,[conversation],"root")
        before=json.loads(path.read_bytes())
        p=subprocess.run([args.bridge.resolve()],input=json.dumps(dict(command="aiNotebook",root=str(root),conversationId="root")),
                         text=True,capture_output=True,check=True,timeout=20,env=dict(os.environ,TEXEED_HOME=str(d/"core")))
        result=json.loads(p.stdout)
        assert result["ok"],result
        turn=result["result"]["conversations"][0]["turns"][0]
        saved=json.loads(path.read_bytes())
        assert turn["answer"]==source and saved["Conversations"][0]["Turns"][0]["Answer"]==source
        assert saved["Conversations"][0]["Draft"]=="原草稿" and saved["FutureNotebook"]==before["FutureNotebook"]
        segment=turn["segments"][0]
        return segment["presentation"]

fixture=(HERE/"fixture.md").read_text().rstrip("\n")
data=read(fixture)
assert [q["level"] for q in data["quotes"]]==[1,1,1,2]
assert [fixture[q["start"]:q["end"]].splitlines()[0].split(" ",2)[0:2] for q in data["quotes"]]==[
    [">","单引"],[">","多引首段"],[">","外层起句"],[">",">"]]
assert [fixture[q["start"]:q["start"]+q["length"]] for q in data["quoteHidden"]]==[
    "> ","> ",">","> ","> ",">","> > ","\\",">","> "]

mixed="比较 2 > 1。\n\n```text\n> 保持源码里的大于号\n```\n\n> 引用包含 `> literal` 和字面 \\>。"
data=read(mixed)
assert len(data["quotes"])==1 and data["quotes"][0]["start"]==mixed.index("> 引用")
assert [mixed[q["start"]:q["start"]+q["length"]] for q in data["quoteHidden"]]==["> ","\\"]
print("PASS quote structure, original offsets, literal mark, code fences, and preserved source, draft and extension data")
