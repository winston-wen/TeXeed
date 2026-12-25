#!/usr/bin/env python3
"""Verify list source offsets without opening the editor."""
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

fixture=(HERE/"fixture.md").read_text().rstrip("\n")
data=read(fixture)
items=data["listItems"]
assert len(items)==12
assert [i["number"] for i in items]==[None,None,None,1,2,9,10,None,None,11,1,2]
assert [i["level"] for i in items]==[1,1,1,1,1,1,1,2,2,1,2,2]
assert [i["leading"] for i in items]==[27,27,27,27,27,36,36,63,63,36,63,63]
assert items[6]["start"]<items[7]["start"]<items[8]["end"]<=items[6]["end"]
assert items[9]["start"]<items[10]["start"]<items[11]["end"]<=items[9]["end"]
show=lambda text,ranges:[text[r["start"]:r["start"]+r["length"]] for r in ranges]
assert show(fixture,data["listHidden"])==["- ","- ","- ","1. ","2. ","9. ","10. ","    - ","    - ","11. ","    1. ","    2. "]

mixed="0. 一位起始\r\n7. 同一列表继续编号而不是照抄\r\n\r\n```text\r\n- 围栏内文字\r\n```\r\n\r\n比较 2 > 1，保留 `1. 代码`。\r\n\r\n> - 引用中的列表"
data=read(mixed)
assert [i["number"] for i in data["listItems"]]==[1,2,None]
assert show(mixed,data["listHidden"])==["0. ","7. ","> - "]
assert show(mixed,data["quoteHidden"])==["> "]
print("PASS list hierarchy, CRLF, original offsets and preserved source, draft and extension data")
