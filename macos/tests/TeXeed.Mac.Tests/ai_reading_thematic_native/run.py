#!/usr/bin/env python3
"""Compare native thematic rules and actual copy, and historical cost."""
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
REF=json.loads((ROOT/"tests/performance-baselines/macos-ai-reading-thematic-20261207/kuma.json").read_bytes())

def verify(report):
    after=("三横线下","星线下","下划线下","列内线下","四格线下","引内线下","引用后","标题后")

    def near(real,expected,tolerance=.065):
        assert abs(real-expected)<tolerance,(real,expected)

    for sample in report["verification"].values():
        for cap in sample["captures"]:
            width=str(cap["width"])
            assert len(cap["rules"])==6
            for rule,(x,y),w in zip(cap["rules"],REF["centers"],REF["widths"][width],strict=True):
                near(rule["x"],x);near(rule["centerY"],y);near(rule["width"],w)
                near(rule["rowHeight"],REF["rowHeight"])
                near(rule["rowTop"],y-REF["rowHeight"]+REF["stroke"]/2)
                assert rule["ink"]["count"]>0,rule
                near(rule["ink"]["left"],2,.51)
                near(rule["ink"]["width"],w,.51)
                near(rule["ink"]["thickness"],REF["stroke"],.51)
            for name,(x,y) in zip(after,REF["afterBaselines"],strict=True):
                row=cap["paragraphs"][name]
                near(row["x"],x);near(row["baseline"],y)
            assert "[1:0.1]" in cap["paragraphs"]["正文"]["text"],cap["paragraphs"]["正文"]
            assert cap["events"]==REF["selection"],cap["events"]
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
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="reply-thematic-"))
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
                 TEXEED_MAC_BRIDGE=str(bridge.resolve()),TEXEED_THEMATIC_VERIFY="1" if verify else "0")
        if args.capture:env["TEXEED_THEMATIC_EVIDENCE"]=str(build_dir)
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
