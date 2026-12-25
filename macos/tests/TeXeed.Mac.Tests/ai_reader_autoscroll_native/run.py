#!/usr/bin/env python3
"""Replay Windows AI-reader autoscroll through native offscreen AppKit."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys
import plistlib
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def compile_probe(source, directory):
    directory.mkdir(parents=True, exist_ok=True)
    snapshot = directory / "sources"
    shutil.copytree(source, snapshot)
    delegate = snapshot / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    app = directory / "ReaderProbe.app/Contents"
    exe = app / "MacOS/ReaderProbe"
    exe.parent.mkdir(parents=True)
    fonts = app / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AIReaderAutoscrollProbe", "CFBundleExecutable": exe.name, "CFBundlePackageType": "APPL",
    }))
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-whole-module-optimization",
                    *sorted(snapshot.glob("*.swift")), HERE / "Probe.swift", "-o", exe], check=True, timeout=180)
    return exe


def seed(directory, fixture):
    project = directory / "Project"
    project.mkdir(parents=True)
    core = directory / "core"
    ai = fixture["ai"]
    nested = fixture["nestedTableVariant"]

    def conversation(identity, nested_table=False, controls=False):
        turns = []
        for entry in ai["turns"]:
            answer = entry["answer"]
            if nested_table and entry["index"] == nested["replaceAnswerAtIndex"]:
                answer = nested["answer"]
            if controls and entry["index"] == 0:
                answer = "[Fixture link](https://example.invalid)\n\n{{text:field}}\n\n" + answer
            stamp = entry["sentAt"]
            turn = {"Id": entry["fixtureId"], "Question": entry["question"], "Prompt": entry["question"], "Answer": answer,
                    "CreatedAt": stamp, "SentAt": stamp, "AnsweredAt": stamp,
                    "Segments": [{"Id": "answer", "Kind": "final", "Text": answer, "CreatedAt": stamp}]}
            if controls:
                turn["texeedFormProtocolVersion"] = 1
            turns.append(turn)
        return {"Id": identity, "Title": ai["name"], "Draft": ai["composerDraft"], "Permission": 2, "Turns": turns}

    key = hashlib.sha256(str(project).upper().encode()).hexdigest().upper()
    notebook = core / "ai/projects" / f"{key}.json"
    notebook.parent.mkdir(parents=True)
    notebook.write_text(json.dumps({"ActiveConversationId": "windows-replay", "Conversations": [
        conversation("windows-replay"), conversation("windows-table", nested_table=True), conversation("mac-controls", controls=True)
    ]}))
    return project, core


def run_trial(executable, directory, fixture, bridge, baseline):
    project, core = seed(directory, fixture)
    env = dict(os.environ, TEXEED_MAC_BRIDGE=str(bridge), TEXEED_HOME=str(core))
    result = subprocess.run([executable, project, *(["--baseline"] if baseline else [])],
                            env=env, text=True, capture_output=True, timeout=30)
    (directory / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before", help="Historical source revision without reader autoscroll")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pairs", type=int, default=1)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="reader-", dir=args.output.resolve()))
    print(f"Evidence: {directory}", flush=True)
    snapshots = {"candidate": ROOT / SOURCES}
    if args.before:
        previous = directory / "previous"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.before, str(SOURCES)), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        snapshots["before"] = previous / SOURCES
    with ThreadPoolExecutor(len(snapshots)) as pool:
        builds = {key: pool.submit(compile_probe, source, directory / ("build-" + key)) for key, source in snapshots.items()}
        binaries = {key: future.result() for key, future in builds.items()}
    fixture = json.loads(args.fixture.read_text())
    pairs = []
    for index in range(args.pairs + 1):
        row = {"index": index, "warmup": index == 0}
        order = list(binaries) if index % 2 else list(reversed(binaries))
        for key in order:
            row[key] = run_trial(binaries[key], directory / f"{key}-{index}", fixture, args.bridge.resolve(), key == "before")
            print(f"{index:02d} {key} passed", flush=True)
        pairs.append(row)
    (directory / "native.json").write_text(json.dumps({"baseline": args.before, "pairs": pairs}, indent=2) + "\n")


if __name__ == "__main__":
    main()
