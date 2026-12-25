#!/usr/bin/env python3
"""Compare native whitespace, mixed list/quote nesting, actual text selection, and historical cost."""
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
REF=json.loads((ROOT/"tests/performance-baselines/macos-ai-reading-list-edges-20261207/kuma.json").read_bytes())

LABELS=("续行前正文","甲无尾空格","甲 lazy","乙双尾空格","乙 lazy","丙无尾空格","丙缩进续行",
        "丁双尾空格","丁缩进续行","过渡到母项","母项第一段","母项第二段","子项 C1","子项 C2","下一母项",
        "过渡到引用","引用开头","引中项 Q1","引中项 Q2","引用尾段","两类嵌套之间","列中母项",
        "列中引用 L1","列中引用次段","恢复同级","参照")


def verify(report):
    def near(real, expected, tolerance=.065):
        assert abs(real-expected)<tolerance,(real,expected)

    for sample in report["verification"].values():
        for cap in sample["captures"]:
            assert cap["events"]==REF["selection"],cap["events"]
            for name,(_,y,baseline,x,ink) in zip(LABELS,REF["coords"],strict=True):
                row=cap["paragraphs"][name]
                near(row["x"],x)
                near(row["y"],y)
                near(row["baseline"],baseline)
                near(row["firstInkX"],ink)
            for actual,expected in zip(cap["quotes"], [[5,520.027,3,146.507],[32,756.787,3,80.253]],strict=True):
                for v,k in zip(actual["frame"],expected,strict=True):
                    near(v,k)
            mark=cap["rules"]
            assert len(mark)==12 and all(not r["number"] and r["ink"]["count"]>0 for r in mark)
            assert [r["x"] for r in mark]==[32,32,32,32,32,59,59,32,49,49,32,32]
            assert cap["code"]["face"]=="CascadiaMono-Regular" and cap["code"]["size"]==14,cap["code"]
            assert cap["code"]["link"]=="texeed-project-source:fixture.md:3",cap["code"]
            near(cap["code"]["baseline"],893.617)
            assert cap["formula"]["image"] and cap["formula"]["resolved"] and cap["formula"]["source"]=="x+1",cap["formula"]
            near(cap["formula"]["baseline"],893.618)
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
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="reply-list-edges-"))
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
