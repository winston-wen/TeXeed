#!/usr/bin/env python3
"""Exercise project window placements and replay the same native actions on an older build."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys
import platform
from statistics import median
import subprocess
import tempfile
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = "\\documentclass{{article}}\n\\begin{{document}}\n{title} fixture.\n\\end{{document}}\n"
FILES = {"A/main.tex": "A", "B/main.tex": "B", "C/main.tex": "C", "D/main.tex": "D", "E/main.tex": "E",
         "F/main.tex": "F", "G/main.tex": "G", "Unknown/main.tex": "Unknown",
         "S/main.tex": "S", "S/other.tex": "other", "Invalid/max.tex": "max", "Invalid/normal.tex": "normal"}


def output(*args):
    return subprocess.check_output(args, cwd=REPO, text=True, timeout=30).strip()


def build(run, name, revision=None):
    destination = run / name
    destination.mkdir()
    if revision:
        paths = output(*mac_history.list_files(revision, str(SOURCES))).splitlines()
        files = {Path(path).name: output("git", "show", mac_history.source(f"{revision}:{path}")) + "\n"
                 for path in paths if path.endswith(".swift")}
    else:
        files = {path.name: path.read_text() for path in (REPO / SOURCES).glob("*.swift")}
    delegate = files["AppDelegate.swift"]
    start = delegate.index("@main struct TeXeedMain")
    end = delegate.index("@MainActor final class AppDelegate", start)
    delegate = delegate[:start] + delegate[end:]
    delegate = delegate.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    delegate = delegate.replace("        window.makeKeyAndOrderFront(nil)\n", "", 1)
    delegate = delegate.replace("private let defaults = UserDefaults.standard",
                                'private let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TEXEED_FRAME_DEFAULTS"]!)!')
    delegate = delegate.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "", 1)
    delegate = delegate.replace("        state.onError = { [weak self] in self?.present($0) }",
                                "        state.onError = { fputs(\"Bridge error: \\($0)\\n\", stderr) }")
    delegate += "\nextension AppDelegate { var probeReady: Bool { state.entry != nil && !state.opening } }\n"
    files["AppDelegate.swift"] = delegate
    files["Probe.swift"] = (HERE / "Probe.swift").read_text()
    for file, source in files.items():
        (destination / file).write_text(source)
    flags = [] if revision else ["-D", "PROJECT_FRAME_CANDIDATE"]
    binary = destination / "probe"
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-j", "6", "-parse-as-library", *flags,
                    *sorted(destination.glob("*.swift")), "-o", binary],
                   check=True, timeout=300)
    return binary


def prepare(profile, bridge):
    profile.mkdir()
    home = profile / "home"
    home.mkdir()
    project = profile / "fixture"
    for file, title in FILES.items():
        target = project / file
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(FIXTURE.format(title=title))
    return dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(profile / "core"),
                TEXEED_MAC_BRIDGE=str(bridge), TEXEED_FRAME_FIXTURE=str(project),
                TEXEED_FRAME_DEFAULTS=f"TeXeed.ProjectFrameProbe.{uuid.uuid4().hex}")


def execute(binary, env, log, *switches):
    result = subprocess.run([binary, *switches], env=env, capture_output=True, text=True, timeout=45)
    log.write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, end="", flush=True)
        result.check_returncode()
    return json.loads(result.stdout)


def discard_preferences(env):
    subprocess.run(["defaults", "delete", env["TEXEED_FRAME_DEFAULTS"]], capture_output=True, timeout=10)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-project-window-frame")
    parser.add_argument("--before", help="Commit to build for comparison")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("Number of pairs must be positive")
    runtime = args.app.resolve() / "Contents/Resources/Runtime"
    if not (runtime / "TeXeed.Mac.Bridge").is_file():
        parser.error(f"No compiled bridge in {runtime}")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    subprocess.run(["cp", "-cR", runtime, run / "Runtime"], check=True, timeout=30)
    bridge = run / "Runtime/TeXeed.Mac.Bridge"

    with ThreadPoolExecutor(max_workers=2) as builds:
        after_build = builds.submit(build, run, "candidate")
        before_build = builds.submit(build, run, "before", args.before) if args.before else None
        candidate = after_build.result()
        before = before_build.result() if before_build else None
    env = prepare(run / "functional", bridge)
    try:
        verification = {"switchProjects": execute(candidate, env, run / "functional/probe.log")}
        verification["minimizedThenClosed"] = execute(candidate, env, run / "functional/seed-e.log", "--seed-e")
        verification["fullscreenThenClosed"] = execute(candidate, env, run / "functional/seed-d.log", "--seed-d")
        for target in ("a", "b", "d", "e"):
            verification["coldLaunch" + target.upper()] = execute(candidate, env, run / f"functional/cold-{target}.log", f"--resume-{target}")
    finally:
        discard_preferences(env)
    (run / "functional.json").write_text(json.dumps(verification, indent=2) + "\n")
    print("PASS project switching, invalid states, fullscreen handoff, and cold launches", flush=True)
    if not args.before:
        return

    binaries = {"before": before, "candidate": candidate}
    pairs = []
    for number in range(args.pairs + 1):
        pair = {}
        for name in (binaries if number % 2 == 0 else reversed(binaries)):
            profile = run / f"{number}-{name}"
            env = prepare(profile, bridge)
            try:
                pair[name] = execute(binaries[name], env, profile / "probe.log", "--measure")
            finally:
                discard_preferences(env)
        if number:
            pairs.append(pair)
        print(f"Paired run {number}/{args.pairs}", flush=True)
    metrics = ("readyMs", "displayedMs", "settledMs", "liveMallocBytes", "visibleControls")
    changes = {
        stage: {metric: median(pair["candidate"][stage][metric] - pair["before"][stage][metric] for pair in pairs)
                for metric in metrics}
        for stage in pairs[0]["before"]
    }
    evidence = {
        "beforeCommit": output("git", "rev-parse", args.before),
        "environment": {"macOS": platform.mac_ver()[0], "macOSBuild": output("sw_vers", "-buildVersion"),
                        "architecture": platform.machine(), "cpu": output("sysctl", "-n", "machdep.cpu.brand_string"),
                        "swift": next(line for line in output("swiftc", "--version").splitlines() if "Apple Swift version" in line)},
        "bridgeSha256": hashlib.sha256(bridge.read_bytes()).hexdigest(),
        "fixtureSha256": hashlib.sha256(json.dumps({path: FIXTURE.format(title=title) for path, title in FILES.items()}).encode()).hexdigest(),
        "conditions": {"windows": "AppKit application with prohibited activation policy and a never-ordered window; native Space operations are captured without dispatch",
                       "configuration": "Optimized Swift with name-scoped preferences and Core data per process; global frame autosave disabled; cached-only PDF",
                       "readyMs": "Open dispatch to selected project's editable source, sampled at 4 ms",
                       "displayedMs": "Through test-driven fullscreen completion callbacks where requested, then layout, offscreen display and Core Animation flush",
                       "settledMs": "Through another 380 ms after display to include the 350 ms persistence debounce",
                       "liveMallocBytes": "Change in live malloc-zone bytes from before opening to settled stage",
                       "visibleControls": "NSControl descendants with bounds intersecting the content root and no hidden ancestor in the hidden layout"},
        "pairs": pairs,
        "pairedMedianChange": changes,
    }
    (run / "native.json").write_text(json.dumps(evidence, indent=2) + "\n")
    print(json.dumps(changes, indent=2), flush=True)


if __name__ == "__main__":
    main()
