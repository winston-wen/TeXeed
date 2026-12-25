#!/usr/bin/env python3
"""Measure native Markdown lexical projection and clipboard text without opening links."""
import argparse
import json
import os
from pathlib import Path
import runpy
import statistics
import subprocess
import tempfile
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parent
HELPERS = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
HISTORY = runpy.run_path(str(HERE.parent / "ai_history_bridge.py"))
ROOT, SOURCE, BUILD = (HELPERS[key] for key in ("ROOT", "SOURCE", "build"))
ANSWER = json.loads((HERE / "fixture.json").read_text())
REFERENCE = json.loads((ROOT / "tests/performance-baselines/macos-ai-reading-lexical-20261207/kuma.json").read_text())


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="lexical-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    candidate = args.probe or BUILD(folder, ROOT / SOURCE, "candidate", HERE / "Probe.swift")

    def sample(probe, bridge, key, theme):
        case = folder / key
        project = case / "project"
        home = case / "user"
        home.mkdir(parents=True)
        if args.imported_fonts:
            fonts = case / "core" / "Fonts"
            fonts.mkdir(parents=True)
            (fonts / "AIParity").symlink_to(args.imported_fonts.resolve(), target_is_directory=True)
        conversation = HISTORY["conversation"]("root", "词法夹具", hour=1, question="校对源文",
                                                answer=ANSWER, draft="保留未发送草稿")
        turn = conversation["Turns"][0]
        turn["Segments"] = [dict(Id="answer", Kind="final", Text=ANSWER, CreatedAt=turn["SentAt"])]
        stored = HISTORY["seed"](case / "core", project, [conversation], "root")
        result = subprocess.run([probe.resolve(), project, theme], text=True, capture_output=True, timeout=40,
                                env=dict(os.environ, TEXEED_HOME=str(case / "core"), CFFIXED_USER_HOME=str(home),
                                         TEXEED_MAC_BRIDGE=str(bridge.resolve())))
        (case / "native.log").write_text(result.stderr)
        if result.returncode:
            raise RuntimeError(result.stderr)
        data = json.loads(result.stdout.splitlines()[-1])
        svg = list((case / "core" / "ai" / "math-svg").glob("*.svg"))
        assert len(svg) == 1, svg
        vector = ElementTree.parse(svg[0]).getroot()
        assert all(node.tag.rsplit("}", 1)[-1] not in ("image", "text") for node in vector.iter())
        data["vector"] = {key: value for key, value in vector.attrib.items() if key.startswith("data-texeed-") or key == "viewBox"}
        (case / "capture.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
        book = json.loads(stored.read_bytes())
        assert book["FutureNotebook"]["opaque"] == [1, 2, 3]
        assert book["Conversations"][0]["Draft"] == "保留未发送草稿"
        assert book["Conversations"][0]["Turns"][0]["Segments"][0]["Text"] == ANSWER
        return data

    report = {"verification": {theme: sample(candidate, args.bridge, theme, theme) for theme in ("dark", "light")}}
    if not args.raw:
        verify(report["verification"], args.imported_fonts is not None)
    if args.baseline_bridge:
        assert args.baseline_probe, "Run the same probe against the baseline sources and bridge"
        report["pairs"] = []
        for i in range(args.pairs + 1):
            variants = [("before", args.baseline_probe, args.baseline_bridge), ("candidate", candidate, args.bridge)]
            pair = {name: sample(probe, bridge, f"{name}-{i}", "dark")
                    for name, probe, bridge in (variants[::-1] if i % 2 else variants)}
            if i:
                report["pairs"].append(pair)
            print("Pair", i, flush=True)
        report["pairedMedianDelta"] = {name: statistics.median(
            pair["candidate"][name] - pair["before"][name] for pair in report["pairs"])
            for name in ("loadedMs", "resizeMs", "netHeapBytes", "visibleControls")}
    (folder / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


def verify(themes, imports):
    def near(actual, expected, tolerance):
        assert abs(actual - expected) < tolerance, (actual, expected)
    for theme, data in themes.items():
        if imports:
            assert data["composerFont"] == f"Sarasa-Mono-SC-{'Light' if theme == 'dark' else 'Regular'}", data
            assert data["composerVersion"].startswith("Version 1.0.40"), data["composerVersion"]
            assert data["vector"]["data-texeed-cjk-font"] == "Source Han Serif SC", data["vector"]
            assert [float(data["vector"][f"data-texeed-{key}"]) for key in ("width", "height", "depth")] == [30, 8.45, .82]
        for capture in data["captures"]:
            expected = REFERENCE["themes"][theme][str(capture["width"])]
            assert capture["copy"] == REFERENCE["copy"]["all"], capture["copy"]
            assert capture["equation"]["source"] == REFERENCE["formula"]["source"]
            near(capture["panelX"], expected["panelX"], .04)
            near(capture["equation"]["start"][0], REFERENCE["formula"]["body"][0], .04)
            lines = [line for line in capture["lines"] if line["text"].strip() and not line["text"].startswith("\ufffc")]
            rows = [line for group in expected["groups"] for line in group]
            for actual, origin in zip(lines, rows, strict=True):
                assert actual["text"].rstrip("\r\n") == origin["text"], (actual, origin)
                near(actual["x"], origin["start"][0], .04)
                if imports:
                    near(actual["baseline"], origin["start"][1], .10)
            for actual, origin in zip(capture["links"], expected["links"], strict=True):
                assert (actual["text"], actual["title"], actual["destination"]) == (origin["text"], origin["title"], origin["title"])
                near(actual["start"][0], origin["start"][0], .04)
                if imports:
                    near(actual["start"][1], origin["start"][1], .10)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--bridge", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--probe", type=Path)
    cli.add_argument("--baseline-bridge", type=Path)
    cli.add_argument("--baseline-probe", type=Path)
    cli.add_argument("--pairs", type=int, default=7)
    cli.add_argument("--imported-fonts", type=Path, help="Directory containing the three exact transferred faces")
    cli.add_argument("--raw", action="store_true", help="Record geometry without asserting parity")
    run(cli.parse_args())
