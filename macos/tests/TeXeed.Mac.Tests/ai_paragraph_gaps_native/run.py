#!/usr/bin/env python3
"""Compare real AppKit baselines and preserved Markdown blank lines."""
import argparse
from hashlib import sha256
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

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
build_probe = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))["build"]
STAMP = "2026-12-07T00:00:00Z"


def build(*args):
    binary = build_probe(*args)
    shutil.copy2(ROOT / "prototypes/ai-chat-v02/fonts/CascadiaMono.ttf", binary.parent.parent / "Resources/Assets/Fonts")
    return binary


def seed(project, home, long=False):
    project.mkdir()
    (project / "main.tex").write_text("内容\n" * 32)
    raw = (HERE / "fixture.md").read_text().rstrip("\n")
    body = raw if not long else raw + "\n\n" + "\n\n".join(
        f"延伸段落{i:03d}：在完整会话布局中保持原有段落；相同内容、相同换行和相同桌面。" for i in range(1, 181)
    )
    store = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    seed = {"ActiveConversationId": "fixture-gap", "FutureNotebook": "original", "Conversations": [
        {"Id": "fixture-gap", "Draft": "保留这些草稿。", "Title": "段间距", "Permission": 0, "Turns": [
            {"Id": "gap-turn", "Question": "段间距对照", "Answer": body, "CreatedAt": STAMP,
             "SentAt": STAMP, "AnsweredAt": STAMP, "Segments": [
                 {"Id": "gap-answer", "Kind": "final", "Text": body, "CreatedAt": STAMP}]}]}]}
    store.write_text(json.dumps(seed, ensure_ascii=False))
    return store, body


def check_pitch(data):
    evidence = json.loads((ROOT / "tests/performance-baselines/macos-ai-paragraph-gaps-20261207/kuma.json").read_text())
    current = json.loads((ROOT / "tests/performance-baselines/macos-ai-reading-20261214/kuma.json").read_text())
    for capture in data["captures"]:
        width = str(capture["width"])
        reference = evidence[width]
        lines = capture["lines"]
        measured = current[width]
        assert [len(p) for p in lines] == [len(p) for p in measured["baselineY"]], width
        assert lines[3][0]["line"].rstrip().endswith(measured["codeLineEnd"]), width
        assert lines[4][0]["line"].rstrip().endswith(measured["formulaLineEnd"]), width
        origin = lines[0][0]["baseline"] - measured["baselineY"][0][0]
        for paragraph, targets in zip(lines, measured["baselineY"]):
            for line, target in zip(paragraph, targets):
                assert abs(line["baseline"] - origin - target) < 0.02, (width, line, target)
        delta = [right[0]["baseline"] - left[-1]["baseline"] for left, right in zip(lines, lines[1:])]
        assert all(abs(gap - target[0]) < 0.02 for gap, target in zip(delta, reference["gaps"])), (width, delta)
        pitch = reference["baselineY"][3][1] - reference["baselineY"][3][0]
        assert all(abs(line["height"] - pitch) < 0.001 and line["pointSize"] == 18
                   for row in lines for line in row), width
        assert abs(capture["formula"]["width"] - reference["formula"]["rect"][2]) < 0.02
        assert abs(capture["formula"]["height"] - reference["formula"]["rect"][3]) < 0.02
        assert abs(capture["formula"]["baseline"] - lines[4][0]["baseline"]) < 0.02
    assert data["captures"][0]["lines"] == data["captures"][-1]["lines"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--raw", action="store_true", help="record coordinates without checking the candidate tolerances")
    options = parser.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="paragraphs-", dir=options.output.resolve()))
    print(run, flush=True)
    candidate = options.probe or build(run, ROOT / SOURCE, "candidate", HERE / "Probe.swift")
    seq = 0

    def trial(program, bridge, theme="dark", long=False):
        nonlocal seq
        seq += 1
        project, home = run / f"{seq}-project", run / f"{seq}-home"
        store, body = seed(project, home, long)
        env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()), CFFIXED_USER_HOME=str(home))
        proc = subprocess.run([program, project, theme], text=True, capture_output=True, timeout=25, env=env)
        (run / f"{seq}.log").write_text(proc.stderr)
        if proc.returncode:
            raise RuntimeError(proc.stderr)
        result = json.loads(proc.stdout.strip().splitlines()[-1])
        (run / f"{seq}.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        book = json.loads(store.read_text())
        live = book["Conversations"][0]
        assert live["Draft"] == "保留这些草稿。" and book["FutureNotebook"] == "original"
        assert live["Turns"][0]["Answer"] == body and live["Turns"][0]["Segments"][0]["Text"] == body
        return result

    verification = {theme: trial(candidate, options.bridge, theme) for theme in ("dark", "light")}
    if not options.raw:
        for data in verification.values():
            check_pitch(data)
    report = {"verification": verification}
    if options.baseline:
        assert options.baseline_bridge
        archive = run / "archive"
        archive.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", archive], input=subprocess.check_output(
            mac_history.archive(options.baseline, str(SOURCE)), cwd=ROOT), check=True)
        prior = build(run, archive / SOURCE, "before", HERE / "Probe.swift")
        samples = []

        def metrics(s):
            resize = s["captures"][1]
            return {**{key: s[key] for key in ("loadedMs", "readyMs", "netHeapBytes")},
                    **{key: resize[key] for key in ("syncMs", "adjustedMs", "visibleControls", "visibleViews")}}

        for i in range(options.pairs + 1):
            order = [("before", prior, options.baseline_bridge), ("candidate", candidate, options.bridge)]
            sample = {key: {size: metrics(trial(bin, bridge, long=size == "long")) for size in ("short", "long")}
                      for key, bin, bridge in (order if i % 2 == 0 else reversed(order))}
            if i:
                samples.append(sample)
            print(f"Pair {i}", flush=True)

        delta = {size: {name: statistics.median(p["candidate"][size][name] - p["before"][size][name] for p in samples)
                        for name in samples[0]["before"][size]}
                 for size in ("short", "long")}
        report.update(baseline=options.baseline, pairs=samples, pairedMedianDelta=delta)
        print(json.dumps(delta), flush=True)
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print("PASS actual paragraph/list baselines, two themes, resize, preserved Markdown and draft")


if __name__ == "__main__":
    main()
