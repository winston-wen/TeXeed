#!/usr/bin/env python3
"""Cold restore and persist the WPF viewport fields with the actual macOS bridge."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import shutil
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
STAMP = "2026-12-07T00:00:00Z"


def fixture(turn_id, inset, offset):
    turns = []
    for i in range(1, 13):
        answer = f"第 {i:02} 轮正文。\n\n"
        for paragraph in range(1, 43 if i == 7 else 13):
            answer += f"第 {i:02} 轮第 {paragraph:02} 段，文字用于辨识视口真正显示的行；各栏宽独立换行。\n\n"
        if i == 7:
            answer = "# 第七轮标题 $x^2$\n\n" + answer
        grouped = 2 <= i <= 4
        turns.append({"Id": f"turn-{i:02}", "Question": f"问题第{i:02}轮", "Answer": answer,
                      "Collapsed": grouped or i == 6, "FoldGroup": "group-2-4" if grouped else None,
                      "FutureTurn": {"keep": i}, "CreatedAt": STAMP, "SentAt": STAMP, "AnsweredAt": STAMP,
                      "Segments": [{"Id": f"segment-{i:02}", "Kind": "final", "Text": answer, "CreatedAt": STAMP}]})
    return {"ActiveConversationId": "root", "FutureNotebook": {"keep": True}, "Conversations": [
        {"Id": "root", "Title": "视口夹具", "Draft": "保留未发送的文字", "Permission": 0, "Turns": turns,
         "FutureConversation": {"keep": True}, "ReadingTurnId": turn_id, "ReadingOffset": offset,
         "ReadingTurnOffset": inset}]}


def build(run, sources, label, probe_source=HERE / "Probe.swift"):
    dest = run / label / "sources"
    shutil.copytree(sources, dest)
    delegate = dest / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    bundle = run / label / "TeXeedReadingViewportProbe.app/Contents"
    probe = bundle / "MacOS/TeXeedReadingViewportProbe"
    probe.parent.mkdir(parents=True)
    fonts = bundle / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    (bundle / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AIViewportProbe", "CFBundleExecutable": probe.name,
        "CFBundlePackageType": "APPL",
    }))
    source = shutil.copy2(probe_source, run / label / "Probe.swift")
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *sorted(dest.glob("*.swift")),
                    source, "-o", probe], check=True)
    return probe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-viewport")
    parser.add_argument("--baseline")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--probe", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="viewport-"))
    print("Evidence:", run, flush=True)
    project = run / "project"
    project.mkdir()
    core = run / "core"
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    home = run / "home"
    home.mkdir()
    bridge = args.bridge.resolve()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge),
               CFFIXED_USER_HOME=str(home), TEXEED_VIEWPORT_STORE=str(store))
    probe = args.probe.resolve() if args.probe else build(run, ROOT / SOURCE, "candidate")

    def write(seed):
        store.write_text(json.dumps(seed, ensure_ascii=False), encoding="UTF-8")

    def trial(bin, mode, width, argument, candidate=True):
        result = subprocess.run([bin, project, str(width), str(argument), mode], text=True,
                                stdout=subprocess.PIPE, check=True, timeout=40,
                                env=dict(env, TEXEED_VIEWPORT_NATIVE="1" if candidate else "0"))
        return json.loads(result.stdout.strip().splitlines()[-1])

    verification = {}
    for width in (876, 520):
        for clip in (16, 496):
            write(fixture("turn-07", clip, 609.705 + (clip - 16)))
            verification[f"expanded-{width}-{clip}"] = trial(probe, "expanded", width, clip)
        write(fixture("turn-03", 496, 1089.705))
        verification[f"group-{width}"] = trial(probe, "group", width, 0)
        normalized = json.loads(store.read_text())["Conversations"][0]
        assert normalized["ReadingTurnId"] == "turn-02" and normalized["ReadingTurnOffset"] == 0
        write(fixture(None, 0, 280))
        verification[f"legacy-{width}"] = trial(probe, "legacy", width, 280)
        write(fixture("turn-07", 496, 1089.705))
        verification[f"new-wheel-{width}"] = trial(probe, "race", width, 0)
    write(fixture(None, 0, 0))
    verification["native-scroll"] = trial(probe, "save", 876, 0)
    saved = json.loads(store.read_text())
    first = saved["Conversations"][0]
    measured = verification["native-scroll"]
    assert first["ReadingTurnId"] == "turn-07", first["ReadingTurnId"]
    assert abs(first["ReadingTurnOffset"] + measured["lastRelativeY"]) < 0.05, first["ReadingTurnOffset"]
    assert abs(first["ReadingOffset"] - measured["lastOffset"]) < 0.05
    assert first["Draft"] == "保留未发送的文字" and first["FutureConversation"]["keep"] and saved["FutureNotebook"]["keep"]
    assert [t["FutureTurn"]["keep"] for t in first["Turns"]] == list(range(1, 13))
    assert [first["Turns"][i]["FoldGroup"] for i in [1, 2, 3]] == ["group-2-4"] * 3
    verification["same-width-reopen"] = trial(probe, "reopen", 876, first["ReadingTurnOffset"])
    verification["new-width-reopen"] = trial(probe, "reopen", 520, first["ReadingTurnOffset"])
    request = {"command": "aiReadViewport", "root": str(project), "conversationId": "root",
               "readingPosition": {"turnId": "absent", "offset": 1, "turnOffset": 0}}
    before = store.read_bytes()
    denied = subprocess.run([bridge], input=json.dumps(request), text=True, capture_output=True, env=env,
                            check=True, timeout=15)
    assert not json.loads(denied.stdout)["ok"] and store.read_bytes() == before
    print("PASS cold restore, WPF-shaped fields, live scrolling, legacy and compact group, and untouched draft/extension data", flush=True)
    report = {"verification": verification}
    if args.baseline:
        baseline = run / "historical"
        baseline.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", baseline], input=subprocess.check_output(
            ["git", "archive", args.baseline, str(SOURCE)], cwd=ROOT), check=True)
        other = build(run, baseline / SOURCE, "before")
        pairs = []
        for i in range(args.pairs + 1):
            pair = {}
            keys = [("before", other), ("candidate", probe)]
            for label, program in keys if i % 2 == 0 else reversed(keys):
                write(fixture("turn-07", 496, 1089.705))
                pair[label] = trial(program, "expanded", 876, 496, label == "candidate")
            if i:
                pairs.append(pair)
            print("Pair", i, flush=True)
        metrics = ("loadedMs", "settledMs", "dispatchMs", "netHeapBytes", "visibleControls", "visibleViews")
        report.update({"baseline": args.baseline, "pairs": pairs,
                       "pairedMedianDelta": {m: statistics.median(x["candidate"][m] - x["before"][m] for x in pairs)
                                             for m in metrics}})
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(report.get("pairedMedianDelta", {})))


if __name__ == "__main__":
    main()
