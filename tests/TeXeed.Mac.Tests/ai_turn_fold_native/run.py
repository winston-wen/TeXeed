#!/usr/bin/env python3
"""Exercise and measure actual AppKit turn folding with persisted WPF state."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T02:00:00Z"


def seed(path, project, count):
    project.mkdir()
    path.parent.mkdir(parents=True)
    turns = []
    for number in range(1, count + 1):
        answer = f"正文第{number:02}轮。 " + "这是可用于对照视口的内容，保留每轮独立的正文。\n\n" * 5
        turns.append({"Id": f"fold-{number}", "Question": f"问题第{number:02}轮", "Answer": answer,
                      "CreatedAt": STAMP, "SentAt": STAMP, "AnsweredAt": STAMP,
                      "Collapsed": number in (4, 5, 6, 7, 9) or number > 20 and number % 4 != 0,
                      "CollapsedSections": {"fixture-heading": True}, "FutureTurn": {"preserve": number},
                      "Segments": [{"Id": f"answer-{number}", "Kind": "final", "Text": answer, "CreatedAt": STAMP}]})
    book = {"ActiveConversationId": "root", "FutureNotebook": {"preserve": True}, "Conversations": [
        {"Id": "root", "Title": "轮次折叠夹具", "Draft": "折叠期间保留草稿", "Permission": 0, "Turns": turns,
         "FutureConversation": {"preserve": True}}]}
    path.write_text(json.dumps(book, ensure_ascii=False))


def read_json(path):
    return json.loads(path.read_text())


def verify_storage(notebook, bridge, project, environment):
    book = read_json(notebook)
    conversation = book["Conversations"][0]
    assert book["FutureNotebook"]["preserve"] and conversation["FutureConversation"]["preserve"]
    for number, turn in enumerate(conversation["Turns"], 1):
        assert turn["FutureTurn"]["preserve"] == number
        assert turn["CollapsedSections"] == {"fixture-heading": True}

    def change(identity, before, after):
        return {"turnId": identity, "before": {"collapsed": before}, "after": {"collapsed": after}}

    # The second precondition conflicts. The first valid edit must not be saved partway.
    request = {"command": "aiTurnFold", "root": str(project), "conversationId": "root",
               "turnFolds": [change("fold-4", True, False), change("fold-5", True, True)]}
    before = notebook.read_bytes()
    result = subprocess.run([bridge], input=json.dumps(request), env=environment, text=True,
                            capture_output=True, timeout=15)
    response = json.loads(result.stdout)
    assert not response["ok"] and notebook.read_bytes() == before, response
    request["turnFolds"] = [None]
    result = subprocess.run([bridge], input=json.dumps(request), env=environment, text=True,
                            capture_output=True, timeout=15)
    response = json.loads(result.stdout)
    assert not response["ok"] and "折叠数据不完整" in response["error"] and notebook.read_bytes() == before, response
    print("PASS atomic conflict and untouched notebook, conversation, heading and turn extension data")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/fold/native", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--measure", type=int, default=0, metavar="SAMPLES")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    project = run / "FoldProject"
    home = run / "home"
    home.mkdir()
    core = run / "core"
    file = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    seed(file, project, 72)
    sources = run / "sources"
    shutil.copytree(args.sources, sources)
    delegate = sources / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    probe = run / "TeXeedFoldProbe.app/Contents/MacOS/TeXeedFoldProbe"
    probe.parent.mkdir(parents=True)
    fonts = probe.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AITurnFoldProbe", "CFBundleExecutable": probe.name,
        "CFBundlePackageType": "APPL",
    }))
    swift_flags = ["-D", "FOLD_MEASUREMENT_ONLY"] if args.measure else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *swift_flags,
                    *map(str, sorted(sources.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)], check=True)
    bridge = args.bridge.resolve()
    environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))
    if args.measure:
        for _ in range(args.measure + 1):
            subprocess.run([probe, "--measure", project], env=environment, check=True, timeout=30)
    else:
        for phase in ("--test", "--reopen"):
            subprocess.run([probe, phase, project], env=environment, check=True, timeout=30)
        verify_storage(file, bridge, project, environment)


if __name__ == "__main__":
    main()
