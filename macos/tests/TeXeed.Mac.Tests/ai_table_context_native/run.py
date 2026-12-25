#!/usr/bin/env python3
"""Replay the KUMA table context-menu event sequence through the AppKit window."""
import argparse
import json
import os
from pathlib import Path
import sys
import runpy
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
shared = runpy.run_path(str(HERE.parent / "ai_formula_table_native/run.py"))
ROOT, SOURCE, build, seed = (shared[key] for key in ("ROOT", "SOURCE", "build", "seed"))
ANSWER = "\n\n".join(["表前正文。", shared["ANSWER"], *(f"表后第 {i} 段正文。" for i in range(36))])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--before")
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="table-context-", dir=args.output.resolve()))
    print(run, flush=True)
    candidate = args.binary or build(run, ROOT / SOURCE, "candidate", HERE / "Probe.swift")

    def trial(binary, label, baseline=False, measure=False):
        project, home, core, book = seed(run / label, ANSWER)
        profile = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home),
                       TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        options = ["--baseline"] if baseline else []
        if measure:
            options.append("--measure")
        call = subprocess.run([binary, project, *options], env=profile, capture_output=True, text=True, timeout=40)
        (project.parent / "probe.stderr").write_text(call.stderr)
        if call.returncode:
            raise RuntimeError(call.stderr)
        output = json.loads(call.stdout.splitlines()[-1])
        (project.parent / "probe.json").write_text(json.dumps(output, ensure_ascii=False, indent=2))
        data = json.loads(book.read_text())
        assert data["FutureData"] == {"keep": True}
        assert data["Conversations"][0]["Draft"] == "保留未发送草稿"
        assert data["Conversations"][0]["Turns"][0]["Answer"] == ANSWER
        return output

    report = {"verification": trial(candidate, "functional")}
    if args.before:
        before = args.baseline_binary
        if before is None:
            snapshot = run / "baseline"
            snapshot.mkdir()
            subprocess.run(["tar", "xf", "-", "-C", snapshot], check=True,
                           input=subprocess.check_output(mac_history.archive(args.before, str(SOURCE)), cwd=ROOT))
            before = build(run, snapshot / SOURCE, "before", HERE / "Probe.swift")
        pairs = []
        for i in range(args.pairs + 1):
            versions = [("baseline", before), ("candidate", candidate)]
            samples = {name: trial(binary, f"{name}-{i}", name == "baseline", measure=True)
                       for name, binary in versions[::(-1 if i % 2 else 1)]}
            if i:
                pairs.append({name: {k: v for k, v in sample.items() if k not in ("cases", "railCommands")}
                              for name, sample in samples.items()})
            print("pair", i, flush=True)
        report["pairs"] = pairs
        report["deltas"] = {key: median(p["candidate"][key] - p["baseline"][key] for p in pairs)
                            for key in ("eventsMs", "settledMs", "heapBytes", "commonEventsMs", "commonHeapBytes", "views", "controls")}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
