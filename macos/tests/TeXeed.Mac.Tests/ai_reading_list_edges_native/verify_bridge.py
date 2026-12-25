#!/usr/bin/env python3
"""Verify continuation and mixed-list source offsets without opening the editor."""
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
        conversation=helpers["conversation"]("root","列表语法",hour=1,question="fixture",answer=source,draft="原草稿")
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

fixture=json.loads((HERE/"fixture.json").read_text())
data=read(fixture)
items=data["listItems"]
assert [item["leading"] for item in items]==[27,27,27,27,27,54,54,27,27,27,27,27]
assert [quote.get("listLeading",0) for quote in data["quotes"]]==[0,27]
hidden={(h["start"],h["length"]) for h in data["listHidden"]}
for padding in ("  \n乙", "  \n  丁", "  丙缩进", "  丁缩进", "  母项第二段"):
    assert (fixture.index(padding),2) in hidden,padding
assert not any(fixture[start:start+length].strip().startswith("甲") for start,length in hidden)
assert fixture.count("  \n")==2
print("PASS list whitespace offsets, quote owners and preserved original source and draft")
