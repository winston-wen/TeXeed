#!/usr/bin/env python3
"""Check commands on the native system AI menu in an isolated TeX project."""
import argparse
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE=Path(__file__).resolve().parent
base=runpy.run_path(str(HERE.parent/"ai_viewport_native/run.py"))
storage=runpy.run_path(str(HERE.parent/"ai_history_bridge.py"))
ROOT,SOURCE,build=(base[k] for k in ("ROOT","SOURCE","build"))
REF=json.loads((ROOT/"tests/performance-baselines/macos-ai-recent-menu-20261207/kuma.json").read_bytes())

def fixture():
    data=[]
    for i,(title,send,updated) in enumerate(REF["fixture"]):
        stamp=lambda time: REF["fixtureDate"]+"T"+time+REF["offset"]
        row=storage["conversation"](f"recent-{i}",title,hour=1 if send else None,question="夹具问题",answer="夹具回答",
                                    draft="保留这份草稿" if i in (0,6) else "")
        row.update(UpdatedAt=stamp(updated),LastSentAt=None)
        for turn in row["Turns"]:
            turn.update(CreatedAt=stamp(send),SentAt=stamp(send),AnsweredAt=stamp(send))
        data.append(row)
    return data

def main():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--bridge",type=Path,required=True)
    cli.add_argument("--output",type=Path,required=True)
    cli.add_argument("--baseline")
    cli.add_argument("--baseline-bridge",type=Path)
    cli.add_argument("--baseline-probe",type=Path)
    cli.add_argument("--probe",type=Path)
    args=cli.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="recent-menu-"))
    print("Evidence:",run,flush=True)
    def compile_probe(sources,label):
        binary=build(run,sources,label,HERE/"Probe.swift")
        destination=binary.parent.parent/"Resources/Assets/Fonts"
        for face in ("Noto-COLRv1.ttf","TeXeedTwemojiVector.ttf"):
            shutil.copy2(ROOT/"prototypes/ai-chat-v02/fonts"/face,destination)
        return binary

    new=args.probe or compile_probe(ROOT/SOURCE,"candidate")

    def trial(binary,label):
        folder=run/label
        home=folder/"home"
        home.mkdir(parents=True)
        project=folder/"project"
        path=storage["seed"](folder/"core",project,fixture(),"recent-0")
        file=project/"main.tex"
        file.write_text(r"\documentclass{article}\begin{document}TeXeed\end{document}"+"\n")
        bridge=args.baseline_bridge if label.startswith("before-") and args.baseline_bridge else args.bridge
        env=dict(os.environ,CFFIXED_USER_HOME=str(home),TEXEED_HOME=str(folder/"core"),TEXEED_MAC_BRIDGE=str(bridge.resolve()))
        result=subprocess.run([binary,file],text=True,capture_output=True,env=env,timeout=35)
        (folder/"native.log").write_text(result.stderr)
        if result.returncode: raise RuntimeError(result.stderr)
        data=json.loads(result.stdout.splitlines()[-1])
        (folder/"native.json").write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
        store=json.loads(path.read_text())
        assert [row["Draft"] for row in store["Conversations"] if row["Id"] in ("recent-0","recent-6")]==["保留这份草稿"]*2
        assert store["FutureNotebook"]["opaque"]==[1,2,3]
        return data

    ok=trial(new,"verify")
    assert ok["initialTitles"]==["AI 对话","AI 设置","其他","管理 AI 会话历史"], ok
    assert ok["titles"]==["AI 对话","AI 设置"]+REF["captions"]+["其他","管理 AI 会话历史"], ok
    assert ok["other"]==[REF["fixture"][5][0]], ok
    assert any("Emoji" in n for n in ok["emojiFaces"]), ok["emojiFaces"]
    assert ok["recentIDs"]==[f"recent-{i}" for i in range(5)]
    assert ok["captions"]==[row[0]+"\n"+REF["timeLabel"]+row[1] for row in REF["fixture"][:5]]
    assert all(ok[key] for key in ("stableDuringRefresh","stableUnchanged","sameProjectResponderDuringMenu","mainWindowFocus","noNewWindow"))
    report={"verification":ok}
    if args.baseline:
        snapshot=run/"source"
        snapshot.mkdir()
        subprocess.run(["tar","xf","-","-C",snapshot],input=subprocess.check_output(
            mac_history.archive(args.baseline, str(SOURCE)),cwd=ROOT),check=True)
        old=args.baseline_probe or compile_probe(snapshot/SOURCE,"before")
        report["pairs"]=[]
        for i in range(8):
            order=[("before",old),("candidate",new)]
            results={name:trial(binary,f"{name}-{i}") for name,binary in (order if i%2==0 else order[::-1])}
            if i:report["pairs"].append(results)
            print("pair",i,flush=True)
        report["pairedMedianDelta"]={k:statistics.median(p["candidate"][k]-p["before"][k] for p in report["pairs"])
                                     for k in ("loadedMs","trackingRefreshMs","twoRefreshesMs","netHeapBytes","menuCommands")}
    (run/"report.json").write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")

if __name__=="__main__":main()
