#!/usr/bin/env python3
"""Compare the native answer's responsive Markdown columns with the KUMA fixture."""
import argparse
import json
import os
from pathlib import Path
import runpy
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
HELPERS = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
HISTORY = runpy.run_path(str(HERE.parent / "ai_history_bridge.py"))
ROOT, SOURCE, BUILD = (HELPERS[key] for key in ("ROOT", "SOURCE", "build"))
ANSWER = (HERE / "fixture.md").read_text().rstrip("\n")
EDGE_ANSWER = (HERE / "edge-fixture.md").read_text().rstrip("\n")
REFERENCE = ROOT / "tests/performance-baselines/macos-ai-reading-columns-20261207/kuma.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--source-root", type=Path, default=ROOT)
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--raw", action="store_true")
    parser.add_argument("--edges", action="store_true")
    parser.add_argument("--plain", action="store_true", help="Control comparison with the same prose and no custom containers")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos/ai-reading-columns")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="columns-", dir=args.output.resolve()))
    print(run, flush=True)
    candidate = args.probe or BUILD(run, args.source_root / SOURCE, "candidate", HERE / "Probe.swift")
    print(candidate, flush=True)

    def trial(probe, bridge, tag, theme, edge=False):
        case = run / tag
        home = case / "home"
        home.mkdir(parents=True)
        project = case / "project"
        answer = EDGE_ANSWER if edge else ANSWER
        if args.plain and not edge:
            answer = "\n\n".join(line for line in answer.splitlines() if line.strip() and not line.startswith(":::"))
        convo = HISTORY["conversation"]("root", "AI 回答自定义分栏合成夹具", hour=1, question="比较两列", answer=answer,
                                        draft="保留未发送草稿")
        turn = convo["Turns"][0]
        turn["Segments"] = [dict(Id="answer", Kind="final", Text=answer, CreatedAt=turn["SentAt"])]
        stored = HISTORY["seed"](case / "core", project, [convo], "root")
        command = [probe.resolve(), project, theme]
        if edge:
            command.append("--edges")
        result = subprocess.run(command, text=True, capture_output=True, timeout=40,
                                env=dict(os.environ, TEXEED_HOME=str(case / "core"), CFFIXED_USER_HOME=str(home),
                                         TEXEED_MAC_BRIDGE=str(bridge.resolve())))
        if result.returncode:
            raise RuntimeError(result.stderr)
        data = json.loads(result.stdout.splitlines()[-1])
        saved = json.loads(stored.read_text())["Conversations"][0]
        assert saved["Draft"] == "保留未发送草稿" and saved["Turns"][0]["Segments"][0]["Text"] == answer
        return data

    data = {theme: trial(candidate, args.bridge, theme, theme) for theme in ("dark", "light")}
    report = {"verification": data}
    if args.edges:
        report["edges"] = trial(candidate, args.bridge, "edges", "dark", edge=True)["edges"]
    if args.baseline_probe:
        assert args.baseline_bridge
        pairs = []
        for sample in range(args.samples):
            variants = [("baseline", args.baseline_probe, args.baseline_bridge), ("candidate", candidate, args.bridge)]
            if sample % 2:
                variants.reverse()
            pairs.append({name: trial(probe, bridge, f"{sample + 1}-{name}", "dark") for name, probe, bridge in variants})
        report["pairs"] = pairs
        report["pairedMedianDelta"] = {key: statistics.median(pair["candidate"][key] - pair["baseline"][key] for pair in pairs)
                                        for key in ("loadedMs", "resizeMs", "netHeapBytes", "visibleControls")}
    (run / "evidence.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    if not args.raw and not args.plain:
        source = json.loads(REFERENCE.read_text())
        for probes in data.values():
            for actual, expected in zip(probes["captures"], source["layouts"], strict=True):
                assert actual["width"] == expected["width"], (actual, expected)
                assert not actual["visibleFence"], actual
                assert actual["clipboard"] == expected["clipboard"], actual
                assert actual["columnsClipboard"] == expected["columnsClipboard"], actual
                assert bool(actual["selectionAfterResize"]) == expected["selectionKept"], actual
                for match, target in zip(actual["words"], expected["words"], strict=True):
                    assert abs(match["x"] - target[0]) <= 0.1 and abs(match["baseline"] - target[1]) <= 0.1, (match, target)
        print("PASS native column geometry, responsive selection and clipboard")
        for item in report.get("edges", []):
            wide = item["width"] >= 651
            rows = item["rows"]
            assert ("公用列间正文。" in item["clipboard"]) != wide, item
            assert ":::" not in item["clipboard"] and "\u2063" not in item["clipboard"], item
            assert any(r["text"] == "\u2063" and r["cells"] == [1] for r in rows) == wide, item
            assert any(r["text"] == "内层右列。" and r["cells"] == ([0, 1] if wide else []) for r in rows), item
            assert any("列内标题" in r["text"] and "[1:1]" in r["text"] for r in rows), item


if __name__ == "__main__":
    main()
