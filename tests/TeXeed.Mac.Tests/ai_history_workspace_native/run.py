#!/usr/bin/env python3
"""Exercise the history tab with 20 isolated sessions and real AppKit focus."""
import argparse
import json
import os
from pathlib import Path
import runpy
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
view = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
storage = runpy.run_path(str(HERE.parent / "ai_history_bridge.py"))
ROOT, SOURCE, build = (view[k] for k in ("ROOT", "SOURCE", "build"))


def fixture():
    return json.loads((HERE / "fixture.json").read_bytes())


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--bridge", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--probe", type=Path)
    cli.add_argument("--baseline")
    cli.add_argument("--baseline-probe", type=Path)
    cli.add_argument("--raw", action="store_true")
    args = cli.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="history-workspace-"))
    print("Evidence:", run, flush=True)
    binary = args.probe or build(run, ROOT / SOURCE, "current", HERE / "Probe.swift")

    def trial(program, key, width, theme, capture=False):
        folder = run / key
        home = folder / "home"
        home.mkdir(parents=True)
        project = folder / "project"
        dest = storage["seed"](folder / "core", project, fixture(), "fixture-0")
        call = subprocess.run([program, project, str(width), theme], text=True, capture_output=True, timeout=35,
                              env=dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
                                       TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
                                       **({"TEXEED_HISTORY_CAPTURE":str(folder)} if capture else {})))
        (folder / "native.log").write_text(call.stderr)
        if call.returncode:
            raise RuntimeError(call.stderr)
        sample = json.loads(call.stdout.splitlines()[-1])
        (folder / "native.json").write_text(json.dumps(sample, ensure_ascii=False, indent=2) + "\n")
        saved = json.loads(dest.read_text())
        by_id = {c["Id"]:c for c in saved["Conversations"]}
        assert len(by_id) == 19 and "fixture-7" not in by_id
        assert by_id["fixture-6"]["Title"] == "07 renamed fixture" and by_id["fixture-0"]["Title"] == "01 正在打开"
        assert by_id["fixture-4"]["Draft"] == "needle42 draft-only" and saved["FutureNotebook"]["opaque"] == [1,2,3]
        return sample

    report = {"verification": {f"{theme}/{width}": trial(binary, f"{theme}-{width}", width, theme, capture=True)
                             for theme in ("dark", "light") for width in (876,450)}}
    if not args.raw:
        ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-history-workspace-20261207/kuma.json").read_bytes())
        for key, sample in report["verification"].items():
            delta = int(key.split("/")[1])-876
            for name, frame in (ref["frames876"] | {"list":ref["listAt876"]}).items():
                expected = frame.copy()
                if name in ("search","list","hint","rename","title","empty"):
                    expected[2] += delta
                if name in ("搜索历史对话","openBadge","selected","跳转页码","上一页","下一页","submit"):
                    expected[0] += delta
                assert len(sample["frames"][name]) == 4 and all(abs(a-b)<.05 for a,b in zip(expected,sample["frames"][name])), (key,name,expected,sample["frames"][name])
            assert sample["entryFocus"] == "搜索 AI 历史对话"
            assert ["会话列表" if x == "TeXeed.AI.HistoryList" else x for x in sample["tab"]] == ref["tabFromSearch"]
            assert sample["reverse"][:2] == ref["backTabFromPage"]
            assert sample["renameFocus"] == "AI 对话标题" and sample["renameSelectionLength"] == len("07 可改名")
            assert all(sample[name] == "window" for name in ("escapeFocus","commitFocus","deleteFocus"))
            assert sample["otherWindows"] == 0 and sample["selectedOutsideFilter"]
            assert sample["visibleTitles"] == ref["page1Rows"] and sample["opened"] == ["fixture-8"]
    if args.baseline:
        before = args.baseline_probe
        if not before:
            old = run / "historical"
            old.mkdir()
            subprocess.run(["tar","xf","-","-C",old], check=True, input=subprocess.check_output(
                ["git","archive",args.baseline,str(SOURCE)], cwd=ROOT))
            before = build(run, old / SOURCE, "before", HERE / "Probe.swift")
        report["pairs"] = []
        for i in range(8):
            steps = [("before", before), ("candidate", binary)]
            sample = {name: trial(program, f"{name}-{i}", 876, "dark")
                      for name, program in (steps if i%2 == 0 else steps[::-1])}
            if i:
                report["pairs"].append(sample)
            print("pair", i, flush=True)
        report["pairedMedianDelta"] = {key: statistics.median(p["candidate"][key]-p["before"][key] for p in report["pairs"])
                                        for key in ("entryMs", "settledMs", "filterMs", "deleteMs", "netHeapBytes", "visibleControls")}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")


if __name__ == "__main__":
    main()
