#!/usr/bin/env python3
"""Compare native inline markup, vector glyphs and actual copy, and historical cost."""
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
ANSWER=json.loads((HERE/"fixture.json").read_text())
REF=json.loads((ROOT/"tests/performance-baselines/macos-ai-reading-20261214/inline.json").read_bytes())

def verify(report):
    def near(actual,expected,tolerance=.06):
        assert abs(actual-expected)<tolerance,(actual,expected)
    for theme,sample in report["verification"].items():
        colors=REF["themes"][theme]
        for cap in sample["captures"]:
            width=str(cap["width"])
            for value,baseline in zip(cap["baseline"],REF["baselines"][width],strict=True):
                near(value,baseline)
            assert cap["selection"]==REF["selection"],cap["selection"]
            for i,mark in enumerate(cap["marks"]):
                italic=i in (0,1,6,9)
                emphasis=i in (2,3,7,8,11)
                assert mark["color"]==colors["link" if i==10 else "emphasis" if emphasis else "ink"],mark
                assert all(f["em"]==18 and f["shear"]==(REF["italicShear"] if italic else 0)
                           for f in mark["fonts"]),mark
                assert {f["face"] for f in mark["fonts"]}=={"IBMPlexSans","HiraginoSansGB-W3"},mark
                assert mark["strike"]==(i in (4,5)),mark
            a=cap["marks"]
            assert a[10]["link"] and a[10]["underline"]==1,a[10]
            for i,k in ((9,"italic"),(10,"link"),(11,"following")):
                near(a[i]["x"],REF["mixedX"][k])
            for actual,(left,right,baseline) in zip(cap["stripes"],REF["strike"]["fragments"][width],strict=True):
                near(actual["x"],left)
                near(actual["baseline"],baseline)
                ink=actual["ink"]
                assert ink["paintRows"]>=1,ink
                near(ink["left"],1,.65)
                near(ink["width"],right-left,.85)
                assert all(abs(y-REF["strike"]["aboveBaseline"])<=.55 for y in ink["fromBaseline"]),ink
            formula=cap["formula"]
            assert formula["image"] and formula["resolved"] and formula["source"]=="x^2+1",formula
            near(formula["baseline"],REF["formulaBaseline"][width])
            near(formula["x"],REF["mixedX"]["formula"])
            for h,w in zip(formula["size"],REF["formulaSize"],strict=True):
                near(h,w,.08)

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
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="reply-inline-markup-"))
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
        row=history["conversation"]("root","行内标记",hour=1,question="核对行文字形",answer=ANSWER,draft="保留草稿")
        turn=row["Turns"][0]
        turn["AnsweredAt"]=turn["SentAt"]
        turn["Segments"]=[dict(Id="list-reply",Kind="final",Text=ANSWER,CreatedAt=turn["SentAt"])]
        store_path=history["seed"](build_dir/"core",project,[row],"root")
        env=dict(os.environ,CFFIXED_USER_HOME=str(home),TEXEED_HOME=str(build_dir/"core"),
                 TEXEED_MAC_BRIDGE=str(bridge.resolve()),TEXEED_INLINE_MARKUP_VERIFY="1" if verify else "0")
        if args.capture:env["TEXEED_INLINE_MARKUP_EVIDENCE"]=str(build_dir)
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

    report={"verification":{theme:trial(probe,theme,theme,args.bridge,not args.raw or args.capture) for theme in ("dark","light")}}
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
