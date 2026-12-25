#!/usr/bin/env python3
"""Replay the fixed Unicode search conversation with native AppKit and the local bridge."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import shutil
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = ROOT / "tests/performance-fixtures/ai-conversation-search.json"
STAMP = "2026-12-05T02:00:00Z"


def seed(directory, formal, controls):
    project = directory / "Project"
    project.mkdir(parents=True)
    core = directory / "core"
    home = directory / "home"
    home.mkdir()
    index = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    index.parent.mkdir(parents=True)
    fixture = json.loads(FIXTURE.read_text())

    def turn(row):
        result = dict(Id=row["id"], Question=row["question"], Prompt=row["question"], Answer=row["answer"],
                      SentAt=STAMP, CreatedAt=STAMP, AnsweredAt=STAMP, EndedAt=STAMP,
                      Segments=[dict(Id="answer", Kind="final", Text=row["answer"], CreatedAt=STAMP)])
        if "foldGroup" in row:
            result.update(Collapsed=True, FoldGroup=row["foldGroup"])
        return result

    main = [turn(row) for row in fixture["turns"]]
    if formal:
        for n in range(5, 41):
            answer = "\n\n".join(f"第{n}轮正文第{i}段。Ordinary text and a few Unicode symbols µ, Λ, café. "
                                  "同一段混排文字用于测量较长的对话查找路径。" for i in range(1, 40))
            row = dict(id=f"filler-{n}", question=f"第{n}问", answer=answer)
            if controls and n > 17:
                row["foldGroup"] = "long-closed-later"
            elif n != 17 or not controls:
                row["foldGroup"] = "long-closed"
            main.append(turn(row))
    conversations = [
        dict(Id="conversation-a", Title="查找词条", Draft=fixture["initialDraft"], Permission=2, Turns=main),
        dict(Id="conversation-b", Title="另一栏", Draft=fixture["otherDraft"], Permission=2,
             Turns=[turn(row) for row in fixture["otherTurns"]]),
    ]
    index.write_text(json.dumps(dict(ActiveConversationId="conversation-a", Conversations=conversations), ensure_ascii=False))
    return project, index, dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home))


def build(binary, revision=None):
    run = binary.parent
    sources = run / "sources"
    if revision:
        snapshot = run / "snapshot"
        snapshot.mkdir()
        archive = subprocess.check_output(mac_history.archive(revision, SOURCE.as_posix()), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", snapshot], input=archive, check=True)
        shutil.copytree(snapshot / SOURCE, sources)
    else:
        shutil.copytree(ROOT / SOURCE, sources)
    # A command-line probe resolves Bundle.main assets beside the executable.
    # Without the release typeface, fallback metrics change every reading line.
    fonts = run / "Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    # The probe hosts the real panes directly in its own offscreen window.
    (sources / "AppDelegate.swift").unlink()
    log = run / "build.log"
    with log.open("w") as output:
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j", "4",
                        *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary],
                       stdout=output, stderr=output, check=True, timeout=210)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--baseline-only", action="store_true")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--controls", action="store_true", help="Measure focus, native clicks and the visible viewport against a recent reference")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-conversation-search")
    args = parser.parse_args()
    if args.pairs < 0 or ((args.pairs or args.baseline_only) and not args.baseline) or (args.pairs and args.baseline_only):
        parser.error("supply a baseline revision for comparison")
    args.output.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="conversation-search-", dir=args.output.resolve()))
    print(f"Evidence: {root}", flush=True)
    versions = ["baseline"] if args.baseline else []
    if not args.baseline_only:
        versions.append("candidate")
    binaries = args.reuse_binaries or root
    if not args.reuse_binaries:
        for version in versions:
            target = binaries / version
            target.mkdir()
            build(target / "probe", args.baseline if version == "baseline" else None)

    def run(version, label, formal=False):
        directory = root / f"{label}-{version}"
        directory.mkdir()
        project, index, env = seed(directory, formal, args.controls)
        env["TEXEED_MAC_BRIDGE"] = str(args.bridge.resolve())
        flags = ["--formal"] if formal else []
        if args.controls:
            flags += ["--controls"]
            if version == "baseline":
                flags += ["--before-controls"]
        elif version == "baseline":
            flags += ["--baseline"]
        process = subprocess.run([binaries / version / "probe", project, FIXTURE, *flags],
                                 capture_output=True, text=True, env=env, timeout=45)
        (directory / "run.log").write_text(process.stdout + process.stderr)
        if process.returncode:
            raise RuntimeError(f"{directory.name} exited {process.returncode}\n{process.stdout}{process.stderr}")
        result = json.loads(process.stdout)
        if not formal:
            saved = json.loads(index.read_text())
            turn = next(item for item in saved["Conversations"][0]["Turns"] if item["Id"] == "a4")
            if "改稿新词" not in turn["Answer"] or "撤稿旧词" in turn["Answer"]:
                raise RuntimeError("The original conversation store did not save the edited answer")
            if "撤稿旧词" not in json.dumps(turn.get("RevisionHistory"), ensure_ascii=False):
                raise RuntimeError("Saving the answer dropped the original from revision history")
            result["savedAnswer"] = turn["Answer"]
            result["originalAnswerRetainedInHistory"] = True
        return result

    results = {
        "baselineRevision": args.baseline,
        "fixtureSHA256": sha256(FIXTURE.read_bytes()).hexdigest(),
        "bridgeSHA256": sha256(args.bridge.read_bytes()).hexdigest(),
        "macOSBuild": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
        "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "scenario": "Native query fields, find buttons, paragraph edit menu and saved answer in a two-pane offscreen window. "
                    "Performance repeats the same four query inputs in 40 mixed-text turns; the visible result sets agree.",
        "functional": {version: run(version, "functional") for version in versions},
    }
    if args.pairs:
        for version in versions:
            run(version, "warmup", formal=True)
        pairs = []
        for index in range(args.pairs):
            order = versions if index % 2 == 0 else versions[::-1]
            pairs.append({version: run(version, f"pair-{index + 1}", formal=True) for version in order})
        results["pairs"] = pairs
        results["warmupPairs"] = 1
        results["medians"] = {
            row["query"]: {
                metric: {
                    name: statistics.median(
                        sample[name]["measurements"][i][metric] if name != "pairedDelta"
                        else sample["candidate"]["measurements"][i][metric] - sample["baseline"]["measurements"][i][metric]
                        for sample in pairs)
                    for name in (*versions, "pairedDelta")
                }
                for metric in ("milliseconds", "netLiveMallocBytes", "visibleControls")
            }
            for i, row in enumerate(pairs[0]["candidate"]["measurements"])
        }
    (root / "observations.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(results.get("medians", results["functional"]), ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
