#!/usr/bin/env python3
"""Measure the actual NSTextLayout fragments and copy ranges of an AI code block."""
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
helpers=runpy.run_path(str(HERE.parent/"ai_viewport_native/run.py"))
history=runpy.run_path(str(HERE.parent/"ai_history_bridge.py"))
ROOT,SOURCE,build=(helpers[k] for k in ("ROOT","SOURCE","build"))
ANSWER=(HERE/"fixture.md").read_text().rstrip("\n")

def main():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--bridge",type=Path,required=True)
    cli.add_argument("--output",type=Path,required=True)
    cli.add_argument("--baseline")
    cli.add_argument("--probe",type=Path)
    cli.add_argument("--baseline-probe",type=Path)
    cli.add_argument("--raw",action="store_true")
    args=cli.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="fenced-code-"))
    print("Evidence:",run,flush=True)
    def compile_probe(source,label):
        binary=build(run,source,label,HERE/"Probe.swift")
        shutil.copy2(ROOT/"prototypes/ai-chat-v02/fonts/CascadiaMono.ttf",binary.parent.parent/"Resources/Assets/Fonts")
        return binary
    probe=args.probe or compile_probe(ROOT/SOURCE,"current")

    def trial(binary,key,theme,verify=False):
        folder=run/key
        home=folder/"home"
        home.mkdir(parents=True)
        project=folder/"project"
        row=history["conversation"]("root","代码围栏",hour=1,question="验证围栏",answer=ANSWER,draft="保留草稿")
        turn=row["Turns"][0]
        turn["AnsweredAt"]=turn["SentAt"]
        turn["Segments"]=[dict(Id="code-reply",Kind="final",Text=ANSWER,CreatedAt=turn["SentAt"])]
        path=history["seed"](folder/"core",project,[row],"root")
        env=dict(os.environ,CFFIXED_USER_HOME=str(home),TEXEED_HOME=str(folder/"core"),TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
                 TEXEED_FENCED_VERIFY="1" if verify else "0",TEXEED_FENCED_EVIDENCE=str(folder))
        result=subprocess.run([binary,project,theme],text=True,capture_output=True,env=env,timeout=35)
        (folder/"native.log").write_text(result.stderr)
        if result.returncode: raise RuntimeError(result.stderr)
        data=json.loads(result.stdout.splitlines()[-1])
        (folder/"native.json").write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
        stored=json.loads(path.read_text())
        assert stored["FutureNotebook"]["opaque"]==[1,2,3]
        assert stored["Conversations"][0]["Draft"]=="保留草稿"
        assert stored["Conversations"][0]["Turns"][0]["Answer"]==ANSWER
        return data

    report={"verification":{theme:trial(probe,theme,theme,verify=not args.raw) for theme in ("dark","light")}}
    if not args.raw:
        ref=json.loads((ROOT/"tests/performance-baselines/macos-ai-fenced-code-20261207/kuma.json").read_bytes())
        geometry=json.loads((ROOT/"tests/performance-baselines/macos-ai-reader-code-wrap-20261214/fences.json").read_bytes())
        for theme,sample in report["verification"].items():
            for cap in sample["captures"]:
                guide=geometry["layout"][str(cap["pane"])]
                assert not cap["hasHorizontalRail"] and cap["portX"] == 0
                assert len(cap["blocks"]) == 3
                landmarks=cap["landmarks"]
                names=[("甲段在代码前","乙段在短"),("乙段在短","丙段位于"),("丙段位于","丁段在超长")]
                for i,(b,(prev,following)) in enumerate(zip(cap["blocks"],names)):
                    lines=b["lines"]
                    first,last=lines[0],lines[-1]
                    assert len(lines)==guide["lines"][i]
                    if i==2:
                        starts=[sum(len(row["text"]) for row in lines[:j]) for j in range(len(lines))]
                        assert starts==guide["starts"], (theme,starts)
                    assert b["copy"].rstrip("\n")==b["sourceDisplay"].rstrip("\n"),(theme,i,b["copy"])
                    assert b["contextCopy"]==b["sourceDisplay"].removesuffix("\n"), (theme,i,b["contextCopy"])
                    assert abs(last["y"]+last["h"]-first["y"]-guide["heights"][i])<.06
                    p=landmarks[prev][-1]
                    n=landmarks[following][0]
                    assert abs(first["y"]-p["y"]-p["h"]-ref["preCodeGap"])<.06
                    assert abs(n["y"]-last["y"]-last["h"]-ref["postCodeGap"])<.06
                    for line_no,line in enumerate(lines):
                        first_pad=ref["codePadding"][1] if line_no==0 else 0
                        last_pad=ref["codePadding"][3] if line_no==len(lines)-1 else 0
                        assert abs(line["h"]-first_pad-last_pad-ref["lineHeight"])<.025,(theme,i,line)
                        assert abs(line["baseline"]-line["y"]-first_pad-ref["baseline"])<.025,(theme,i,line)
                        assert abs(line["x"]-p["x"]-ref["codeFirstAdvanceFromBody"])<.03
                        assert line["pt"]==ref["pointSize"] and line["font"].startswith("CascadiaMono")
                    if i==1: assert [j+1 for j,l in enumerate(lines) if not l["text"].strip()]==ref["pythonEmptyRows"]
                events=cap["events"]
                assert events["readingFocus"] and "Reply" in events["tab"], events
                assert not events["unselectedCopy"] and events["contextCommand"] and events["selectedCopy"] and events["selectionHeld"],events
                assert events["offsetHorizontal"]==events["offsetInitial"], events
                assert events["offsetVertical"][1]>events["offsetInitial"][1], events
                assert abs(events["ink"]["inkHeight"]-guide["heights"][-1])<=1.05, events["ink"]
                assert abs(events["ink"]["inkWidth"]-guide["surface"])<=1.05,events["ink"]
    if args.baseline:
        before=args.baseline_probe
        if not before:
            snapshot=run/"historical"
            snapshot.mkdir()
            subprocess.run(["tar","xf","-","-C",snapshot],input=subprocess.check_output(
                mac_history.archive(args.baseline, str(SOURCE)),cwd=ROOT),check=True)
            before=compile_probe(snapshot/SOURCE,"before")
        report["pairs"]=[]
        for i in range(8):
            order=[("before",before),("candidate",probe)]
            pair={name:trial(binary,f"{name}-{i}","dark") for name,binary in (order if i%2==0 else order[::-1])}
            if i:report["pairs"].append(pair)
            print("pair",i,flush=True)
        report["pairedMedianDelta"]={metric:statistics.median(p["candidate"][metric]-p["before"][metric] for p in report["pairs"])
                                     for metric in ("loadedMs","resizeMs","netHeapBytes","visibleControls")}
    (run/"report.json").write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")

if __name__=="__main__":main()
