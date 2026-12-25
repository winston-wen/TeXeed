#!/usr/bin/env python3
"""Compare nested native quote rules, actual text selection, and historical cost."""
import argparse
import json
import os
from pathlib import Path
import sys
import runpy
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
REF=json.loads((ROOT/"tests/performance-baselines/macos-ai-reading-quotes-20261207/kuma.json").read_bytes())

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
    run=Path(tempfile.mkdtemp(dir=args.output.resolve(),prefix="reply-quote-"))
    print("Evidence:",run,flush=True)
    probe=args.probe or build(run,ROOT/SOURCE,"current",HERE/"Probe.swift")

    def trial(binary,key,theme,bridge,verify=False):
        build_dir=run/key
        home=build_dir/"home"
        home.mkdir(parents=True)
        project=build_dir/"project"
        row=history["conversation"]("root","引用段",hour=1,question="核对引用段",answer=ANSWER,draft="保留草稿")
        turn=row["Turns"][0]
        turn["AnsweredAt"]=turn["SentAt"]
        turn["Segments"]=[dict(Id="quote-reply",Kind="final",Text=ANSWER,CreatedAt=turn["SentAt"])]
        store_path=history["seed"](build_dir/"core",project,[row],"root")
        env=dict(os.environ,CFFIXED_USER_HOME=str(home),TEXEED_HOME=str(build_dir/"core"),
                 TEXEED_MAC_BRIDGE=str(bridge.resolve()),TEXEED_QUOTE_VERIFY="1" if verify else "0")
        if args.capture:env["TEXEED_QUOTE_EVIDENCE"]=str(build_dir)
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
        for theme,sample in report["verification"].items():
            for cap in sample["captures"]:
                width=cap["width"]; expected=REF["frames"][str(width)]
                assert len(cap["rules"])==4,cap["rules"]
                for idx,(real,ref) in enumerate(zip(cap["rules"],expected)):
                    assert real["level"]==(2 if idx==3 else 1)
                    for key,gold in zip(("x","y","h"),(ref[0],ref[1],ref[3])):
                        assert abs(real[key]-gold)<.08,(theme,width,idx,key,real[key],gold)
                    ink=real["ink"]
                    assert abs(ink["measuredHeight"]-ref[3])<=1.02 and ink["measuredWidth"]==3,ink
                    assert all(abs(int(ink["color"][i:i+2],16)-int(REF["colors"][theme][i:i+2],16))<=1 for i in (1,3,5))
                for label,ref in REF["paragraphs"].items():
                    r=cap["paragraphs"][label]
                    assert abs(r["x"]-ref[5])<.06 and abs(r["firstInkX"]-ref[0])<.04,(label,r,ref)
                    assert len(r["lines"])==ref[3 if width==876 else 4]
                    if label!="恢复正文":
                        assert abs(r["baseline"]-ref[1 if width==876 else 2])<.08,(label,r["baseline"],ref[1 if width==876 else 2])
                event=cap["events"]
                assert event["paragraphCopy"]==REF["crossLayerPlainText"].splitlines()[1],event
                assert event["selectedCopy"]==REF["crossLayerPlainText"],event
                assert event["disabledBeforeDrag"] and event["enabledAfterDrag"] and event["selectedAfterMenu"],event
    if args.baseline:
        other=args.baseline_probe
        if not other:
            prior=run/"historical";prior.mkdir()
            subprocess.run(["tar","xf","-","-C",prior],input=subprocess.check_output(
                mac_history.archive(args.baseline, str(SOURCE)),cwd=ROOT),check=True)
            other=build(run,prior/SOURCE,"before",HERE/"Probe.swift")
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
