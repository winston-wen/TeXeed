#!/usr/bin/env python3
"""Compare native AI commands with the preceding build using the same notebook fixture."""

import argparse
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tarfile
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
BASELINE = "3bc6224"


def stamp(hours):
    return (datetime(2025, 1, 8, tzinfo=timezone.utc) + timedelta(hours=hours)).isoformat()


def fixture(work):
    project = work / "ResearchNote"
    shutil.copytree(REPO / "examples/ResearchNote", project, ignore=shutil.ignore_patterns(".texeed"))
    storage = work / "core/ai/projects"
    storage.mkdir(parents=True)
    rows = []
    for index, (created, sent, last) in enumerate([(1, 2, 1), (0, 1, 10), (1, 30, 3), (20, None, None),
                                                   (1, 5, 40), (1, 15, None)], 1):
        rows.append({"Id": f"sent-{index}", "Title": f"已发送 {index}", "UpdatedAt": stamp(24 - index),
                     "LastSentAt": stamp(last) if last is not None else None,
                     "Turns": [{"Id": f"turn-{index}", "Question": f"问题 {index}", "Answer": f"唯一答案 {index}",
                                "CreatedAt": stamp(created), "SentAt": stamp(sent) if sent is not None else None,
                                "Segments": []}]})
    rows.extend({"Id": f"draft-{index}", "Title": f"未发送 {index}", "Draft": f"保留草稿 {index}",
                 "Turns": [], "UpdatedAt": stamp(48 + index)} for index in range(69))
    key = sha256(str(project).upper().encode()).hexdigest().upper()
    (storage / (key + ".json")).write_text(json.dumps({"ActiveConversationId": "sent-1", "Conversations": rows},
                                                    ensure_ascii=False))
    return project / "main.tex"


def build(root, output):
    directory = output / "source"
    shutil.copytree(root / SOURCES, directory)
    delegate = directory / "AppDelegate.swift"
    code = delegate.read_text()
    delegate.write_text(code[:code.index("@main struct TeXeedMain")] + code[code.index("@MainActor final class AppDelegate"):])
    binary = output / "HistoryProbe"
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-parse-as-library", *map(str, sorted(directory.glob("*.swift"))),
                    str(HERE / "Probe.swift"), "-o", str(binary)], check=True, timeout=180)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--baseline-app", required=True, type=Path, help="AppKit build 5 package from 3bc6224")
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--pairs", type=int, default=5)
    args = parser.parse_args()
    target = args.output.resolve()
    target.parent.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=target.parent, prefix="history-perf-"))
    print("Evidence:", run, flush=True)
    old = run / "baseline-git"
    old.mkdir()
    archive = subprocess.check_output(["git", "archive", BASELINE, str(SOURCES)], cwd=REPO)
    with tarfile.open(fileobj=io.BytesIO(archive)) as files:
        files.extractall(old, filter="data")
    builds = {"baseline": build(old, run / "baseline"), "candidate": build(REPO, run / "candidate")}
    bridges = {label: app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
               for label, app in (("baseline", args.baseline_app), ("candidate", args.app))}
    result = {"baselineCommit": BASELINE, "machine": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"],
                                                                            text=True).strip(),
              "macOS": platform.mac_ver()[0], "scenario": "TeXeed native 1200 × 720; 75 conversations", "pairs": []}
    for index in range(args.pairs + 1):
        pair = {}
        order = tuple(builds) if index % 2 else tuple(reversed(builds))
        for label in order:
            work = run / f"{index}-{label}"
            project = fixture(work)
            home = work / "home"
            home.mkdir()
            env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(work / "core"),
                       TEXEED_MAC_BRIDGE=str(bridges[label]))
            process = subprocess.run([builds[label], "--probe", project], env=env, text=True, capture_output=True, timeout=45)
            (work / "process.log").write_text(process.stdout + process.stderr)
            if process.returncode:
                raise RuntimeError(f"{label} probe failed in {work}: {process.stderr}")
            pair[label] = json.loads(next(line for line in process.stdout.splitlines() if line.startswith("{")))
        if index:
            result["pairs"].append(pair)
    target.write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
