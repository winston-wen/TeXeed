#!/usr/bin/env python3
"""Compare native list markers, actual text selection, and historical cost."""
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
REF=json.loads((ROOT/"tests/performance-baselines/macos-ai-reading-lists-20261207/kuma.json").read_bytes())

def verify(report):
    bounds=[("无序短项","无序代码项"),("单位编号","连排编号"),("九号起始","内层有序 Inner Two"),
            ("内层无序 Inner","内层无序末尾"),("内层有序 Inner One","内层有序 Inner Two")]
    marker_x=[32,32,32,32,32,41,41,68,68,41,68,68]

    def near(real, ref, tolerance=.06):
        assert abs(real-ref)<tolerance, (real,ref)

    for theme, sample in report["verification"].items():
        for cap in sample["captures"]:
            width=cap["width"]
            paragraphs=cap["paragraphs"]
            assert len(cap["rules"])==12,cap["rules"]
            for rule, number, left in zip(cap["rules"], [0,0,0,1,2,9,10,0,0,11,1,2], marker_x):
                assert rule["number"]==number and rule["x"]==left,rule
                pixel=rule["ink"]
                assert pixel["count"]>0,rule
                if number:
                    near(pixel["right"],-REF["periodRightGap"],.65)
                else:
                    near(pixel["left"],REF["bulletLeftRelativeToText"],.8)
                    near(pixel["height"],REF["bulletSize"],.8)
                    near(pixel["top"]+pixel["height"]/2,-REF["bulletCenterAboveBaseline"],.8)
            for (first,last),(x,y,w,h) in zip(bounds,REF["frames"][str(width)]):
                near(paragraphs[first]["y"],y)
                near(cap["right"]-x,w)
                final=paragraphs[last]["lines"][-1]
                near(final[1]+final[2]-paragraphs[first]["y"],h)
            long=paragraphs["无序长项"]["lines"]
            assert len(long)==REF["longItemLines"][str(width)]
            assert all(x==32 for x,_,_ in long),long
            assert cap["code"]["face"]=="CascadiaMono-Regular" and cap["code"]["size"]==14,cap["code"]
            near(cap["code"]["baseline"],paragraphs["无序代码项"]["baseline"])
            for rule,y in zip(cap["rules"],REF["baselines"][str(width)]["items"]):
                near(rule["baseline"],y)
            for name,y in zip(("列表前正文","正文转到一位数列表","正文转到九起始列表","恢复正文"),
                              REF["baselines"][str(width)]["prose"]):
                near(paragraphs[name]["baseline"],y)
            assert cap["events"]==REF["selection"],(theme,width,cap["events"])
        assert sample["captures"][0]["paragraphs"]==sample["captures"][-1]["paragraphs"]

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge",type=Path,required=True)
    parser.add_argument("--baseline-bridge",type=Path)
    parser.add_argument("--output",type=Path,required=True)
    parser.add_argument("--probe",type=Path)
    parser.add_argument("--baseline-probe",type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--raw",action="store_true")
    parser.add_argument("--capture",action="store_true")
    args=parser.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="reply-list-"))
    print("Evidence:",run,flush=True)
    def compile_probe(sources,label):
        binary=build(run,sources,label,HERE/"Probe.swift")
        fonts=binary.parent.parent/"Resources/Assets/Fonts"
        shutil.copy2(ROOT/"prototypes/ai-chat-v02/fonts/CascadiaMono.ttf",fonts)
        return binary
    probe=args.probe or compile_probe(ROOT/SOURCE,"current")

    def trial(binary,key,theme,bridge,verify=False):
        build_dir=run/key
        home=build_dir/"home"
        home.mkdir(parents=True)
        project=build_dir/"project"
        row=history["conversation"]("root","列表",hour=1,question="核对列表",answer=ANSWER,draft="保留草稿")
        turn=row["Turns"][0]
        turn["AnsweredAt"]=turn["SentAt"]
        turn["Segments"]=[dict(Id="list-reply",Kind="final",Text=ANSWER,CreatedAt=turn["SentAt"])]
        store_path=history["seed"](build_dir/"core",project,[row],"root")
        env=dict(os.environ,CFFIXED_USER_HOME=str(home),TEXEED_HOME=str(build_dir/"core"),
                 TEXEED_MAC_BRIDGE=str(bridge.resolve()),TEXEED_LIST_VERIFY="1" if verify else "0")
        if args.capture:env["TEXEED_LIST_EVIDENCE"]=str(build_dir)
        p=subprocess.run([binary,project,theme],env=env,text=True,capture_output=True,timeout=45)
        (build_dir/"native.log").write_text(p.stderr)
        if p.returncode:raise RuntimeError(p.stderr)
        data=json.loads(p.stdout.splitlines()[-1])
        (build_dir/"native.json").write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n")
        stored=json.loads(store_path.read_text())
        assert stored["FutureNotebook"]["opaque"]==[1,2,3]
        assert stored["Conversations"][0]["Draft"]=="保留草稿"
        assert stored["Conversations"][0]["Turns"][0]["Answer"]==ANSWER
        return data

    report={"verification":{theme:trial(probe,theme,theme,args.bridge,not args.raw) for theme in ("dark","light")}}
    if not args.raw:
        verify(report)
    if args.baseline:
        other=args.baseline_probe
        if not other:
            prior=run/"historical";prior.mkdir()
            subprocess.run(["tar","xf","-","-C",prior],input=subprocess.check_output(
                mac_history.archive(args.baseline, str(SOURCE)),cwd=ROOT),check=True)
            other=compile_probe(prior/SOURCE,"before")
        report["pairs"]=[]
        for i in range(8):
            order=[("before",other,args.baseline_bridge or args.bridge),("candidate",probe,args.bridge)]
            sample={name:trial(binary,f"{name}-{i}","dark",bridge) for name,binary,bridge in (order if i%2==0 else order[::-1])}
            if i:report["pairs"].append(sample)
            print("pair",i,flush=True)
        report["pairedMedianDelta"]={k:statistics.median(p["candidate"][k]-p["before"][k] for p in report["pairs"])
                                     for k in ("loadedMs","resizeMs","netHeapBytes","visibleControls")}
    (run/"report.json").write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")

if __name__=="__main__":main()
