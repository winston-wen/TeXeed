#!/usr/bin/env python3
"""Cold restore and persist the WPF viewport fields with the actual macOS bridge."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import plistlib
import shutil
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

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
    subprocess.run(["swiftc", "-j", "6", "-swift-version", "5", "-parse-as-library", *sorted(dest.glob("*.swift")),
                    source, "-o", probe], check=True)
    return probe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-viewport")
    parser.add_argument("--baseline")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--legacy-offsets", action="store_true", help="restore only an old absolute reading offset")
    parser.add_argument("--record-legacy-offsets", action="store_true", help="record old UI behavior without asserting the target position")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="viewport-"))
    print("Evidence:", run, flush=True)
    project = run / "project"
    project.mkdir()
    core = run / "core"
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    position = Path(str(store) + "." + sha256(b"root").hexdigest().upper() + ".position")
    home = run / "home"
    home.mkdir()
    bridge = args.bridge.resolve()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge),
               CFFIXED_USER_HOME=str(home), TEXEED_VIEWPORT_STORE=str(store), TEXEED_VIEWPORT_POSITION=str(position))
    probe = args.probe.resolve() if args.probe else build(run, ROOT / SOURCE, "candidate")

    def read_position():
        # Exercise a fresh bridge read as well as the physical sidecar.
        data = json.loads(store.read_text())["Conversations"][0]
        result = subprocess.run([bridge], input=json.dumps(dict(command="aiNotebook", root=str(project))),
                                capture_output=True, text=True, env=env, check=True, timeout=15)
        pos = json.loads(result.stdout.splitlines()[-1])["result"]["conversations"][0]["readingPosition"]
        for name in ("Offset", "TurnId", "TurnOffset"):
            data["Reading" + name] = pos.get(name[0].lower() + name[1:])
        return data

    def write(seed):
        position.unlink(missing_ok=True)
        store.write_text(json.dumps(seed, ensure_ascii=False), encoding="UTF-8")

    def trial(bin, mode, width, argument, candidate=True):
        result = subprocess.run([bin, project, str(width), str(argument), mode], text=True,
                                stdout=subprocess.PIPE, check=True, timeout=40,
                                env=dict(env, TEXEED_VIEWPORT_NATIVE="1" if candidate else "0"))
        return json.loads(result.stdout.strip().splitlines()[-1])

    def build_baseline():
        baseline = run / "historical"
        baseline.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", baseline], input=subprocess.check_output(
            mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT), check=True)
        return build(run, baseline / SOURCE, "before")

    verification = {}
    if args.legacy_offsets:
        def legacy(offset):
            current = fixture(None, 0, offset)
            conversation = current["Conversations"][0]
            conversation.pop("ReadingTurnId")
            conversation.pop("ReadingTurnOffset")
            return current

        for width in (876, 520):
            write(legacy(0))
            bounds = trial(probe, "legacy-bounds", width, 0)
            verification[f"bounds-{width}"] = bounds
            for name, offset in [("folded", bounds["groupTop"] + 14), ("deep", bounds["longTurnTop"] + 496),
                                 ("bottom", bounds["bottom"] + 1000)]:
                write(legacy(offset))
                result = trial(probe, "legacy-deep", width, offset, not args.record_legacy_offsets)
                saved = json.loads(store.read_text())
                conversation = read_position()
                assert conversation["Draft"] == "保留未发送的文字" and conversation["FutureConversation"]["keep"]
                assert [conversation["Turns"][i]["FoldGroup"] for i in (1, 2, 3)] == ["group-2-4"] * 3
                result["seedOffset"] = offset
                result["persisted"] = {key: conversation.get(key) for key in ("ReadingTurnId", "ReadingTurnOffset", "ReadingOffset")}
                if not args.record_legacy_offsets:
                    assert abs(conversation["ReadingOffset"] - result["savedOffset"]) < 0.55
                    if name in {"folded", "deep"}:
                        assert conversation["ReadingTurnId"] == ("turn-02" if name == "folded" else "turn-07")
                        assert abs(conversation["ReadingTurnOffset"] - (14 if name == "folded" else 496)) < 0.55
                verification[f"{name}-{width}"] = result
            write(legacy(bounds["bottom"] + 1000))
            verification[f"new-wheel-{width}"] = trial(probe, "race", width, 0, not args.record_legacy_offsets)
        report = {"verification": verification}
        if args.baseline:
            other = build_baseline()
            pairs = []
            bounds = verification["bounds-520"]
            for i in range(args.pairs + 1):
                pair = {"deep": {}, "bottom": {}}
                for name, offset in [("deep", bounds["longTurnTop"] + 496), ("bottom", bounds["bottom"] + 1000)]:
                    programs = [("before", other), ("candidate", probe)]
                    for side, program in programs if i % 2 == 0 else reversed(programs):
                        write(legacy(offset))
                        pair[name][side] = trial(program, "legacy-measure", 520, offset, side == "candidate")
                if i:
                    pairs.append(pair)
                print("Legacy pair", i + 1, flush=True)
            report.update({"baseline": args.baseline, "pairs": pairs})
        (run / "legacy.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        return
    for width in (876, 520):
        for clip in (16, 496):
            write(fixture("turn-07", clip, 609.705 + (clip - 16)))
            verification[f"expanded-{width}-{clip}"] = trial(probe, "expanded", width, clip)
        write(fixture("turn-03", 496, 1089.705))
        verification[f"group-{width}"] = trial(probe, "group", width, 0)
        normalized = read_position()
        assert normalized["ReadingTurnId"] == "turn-02"
        relative = verification[f"group-{width}"]["lastRelativeY"]
        assert abs(normalized["ReadingTurnOffset"] - max(0, -relative)) < 0.05
        write(fixture(None, 0, 280))
        verification[f"legacy-{width}"] = trial(probe, "legacy", width, 280)
        write(fixture("turn-07", 496, 1089.705))
        verification[f"new-wheel-{width}"] = trial(probe, "race", width, 0)
    write(fixture(None, 0, 0))
    verification["native-scroll"] = trial(probe, "save", 876, 0)
    saved = json.loads(store.read_text())
    first = read_position()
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
    before = store.read_bytes(), position.read_bytes()
    denied = subprocess.run([bridge], input=json.dumps(request), text=True, capture_output=True, env=env,
                            check=True, timeout=15)
    assert not json.loads(denied.stdout)["ok"] and (store.read_bytes(), position.read_bytes()) == before
    print("PASS cold restore, WPF-shaped fields, live scrolling, legacy and compact group, and untouched draft/extension data", flush=True)
    report = {"verification": verification}
    if args.baseline:
        other = build_baseline()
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
