#!/usr/bin/env python3
"""Verify the exact rule/style offsets and heading disambiguation without opening the editor."""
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
marks=[s for s in data["styles"] if s["traits"]==64]
assert [fixture[m["start"]:m["start"]+m["length"]] for m in marks]==["---","***","___","  ***","    ---","> ___"]
assert len(data["headings"])==1
heading=data["headings"][0]
assert heading["level"]==2 and fixture[heading["titleStart"]:heading["titleStart"]+heading["titleLength"]]=="正文"
assert any(fixture[s["start"]:s["start"]+s["length"]+4]=="  列内线下" for s in data["styles"] if s["traits"]==1)
mixed="***\n\n```text\n---\n```\n\n这是字面 \\_\\_\\_。"
data=read(mixed)
assert len([s for s in data["styles"] if s["traits"]==64])==1
print("PASS thematic AST, code/literal disambiguation, Setext and original source")
