#!/usr/bin/env python3
"""Verify native outline pointer and keyboard behavior in a hidden ResearchNote window."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(source_root, binary):
    sources = binary.parent / "sources"
    shutil.copytree(source_root / SOURCES, sources)
    application = sources / "AppDelegate.swift"
    code = application.read_text()
    start = code.index("@main struct TeXeedMain")
    end = code.index("@MainActor final class AppDelegate")
    code = code[:start] + code[end:]
    code = code.replace("        window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    application.write_text(code)
    subprocess.run(["swiftc", "-O", "-j", "6", "-swift-version", "5", "-parse-as-library",
                    *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=180)


def run(binary, bridge, directory, before):
    directory.mkdir(parents=True, exist_ok=True)
    project = directory / "ResearchNote"
    shutil.copytree(REPO.parent / "examples/ResearchNote", project, ignore=shutil.ignore_patterns(".texeed"))
    home = directory / "settings"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(directory / "core"),
               TEXEED_MAC_BRIDGE=str(bridge), TEXEED_OUTLINE_PROJECT=str(project / "main.tex"))
    command = [binary, "--before"] if before else [binary]
    result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=45)
    (directory / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise SystemExit(result.stdout + result.stderr)
    return json.loads(result.stdout)


def paired(baseline, candidate, bridge, directory, count):
    pairs = []
    binaries = {"baseline": baseline, "candidate": candidate}
    for index in range(count):
        pair = {}
        order = tuple(binaries) if index % 2 == 0 else tuple(reversed(binaries))
        for key in order:
            pair[key] = run(binaries[key], bridge, directory / f"{index + 1}-{key}", key == "baseline")
        pairs.append(pair)
    medians = {}
    for action in ("single", "collapsedDouble", "expandedDouble", "keyboardNavigation"):
        medians[action] = {}
        for metric in ("milliseconds", "netLiveHeap", "controls"):
            before = [pair["baseline"][action][metric] for pair in pairs]
            after = [pair["candidate"][action][metric] for pair in pairs]
            medians[action][metric] = {"baseline": median(before), "candidate": median(after),
                                       "pairedDelta": median(new - old for old, new in zip(before, after))}
    return {
        "fixture": "ResearchNote, 1260 × 767 AppKit content area",
        "host": {
            "processor": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
            "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
        },
        "bridgeSHA256": sha256(bridge.read_bytes()).hexdigest(),
        "schedule": "Alternating pairs, each run in a clean offscreen process on a project copy",
        "method": "Local event dispatch through first layout. Net live malloc heap and visible sidebar controls after another 70 ms.",
        "medians": medians,
        "pairs": pairs,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--source-root", type=Path, default=REPO)
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--against", type=Path, help="Pair with the specified baseline probe")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-outline-navigation")
    args = parser.parse_args()
    if args.against and (args.before or not args.binary or args.pairs < 1):
        parser.error("--against requires a candidate --binary and a positive pair count")
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="outline-", dir=args.output.resolve()))
    binary = args.binary.resolve() if args.binary else directory / "probe"
    if not args.binary:
        build(args.source_root.resolve(), binary)
    bridge = args.bridge.resolve()
    if args.against:
        evidence = paired(args.against.resolve(), binary, bridge, directory, args.pairs)
        print(json.dumps(evidence["medians"], ensure_ascii=False, indent=2, sort_keys=True))
    else:
        evidence = run(binary, bridge, directory, args.before)
        print(json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True))
    (directory / "evidence.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    print(directory)


if __name__ == "__main__":
    main()
