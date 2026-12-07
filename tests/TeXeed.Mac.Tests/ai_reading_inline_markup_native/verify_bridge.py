#!/usr/bin/env python3
"""Verify original inline markup delimiter projections without opening the editor."""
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

for source, style in [("^上标 Sup^",4),("++双加号 Plus++",2),("==高亮 Mark==",2),
                      ("~单波浪 TildA~",8),("~~删除线 TildB~~",8)]:
    data=read(source)
    assert [s["traits"] for s in data["styles"]]==[1,style,1],data
    hidden=[source[s["start"]:s["start"]+s["length"]] for s in data["styles"] if s["traits"]==1]
    assert hidden[0]==hidden[1] and len(hidden)==len(data["styles"])-1,hidden
print("PASS inline style projections even without other Markdown; original source and draft retained")
