#!/usr/bin/env python3
"""Exercise the actual TeXeed welcome, frame restore and project menu in a small AppKit window."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-window-minimum")
    args = parser.parse_args()
    bridge = args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    if not bridge.is_file():
        parser.error(f"Missing compiled bridge: {bridge}")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)

    sources = sorted(args.sources.glob("*.swift"))
    original = args.sources / "AppDelegate.swift"
    delegate = original.read_text()
    start = delegate.index("@main struct TeXeedMain")
    end = delegate.index("@MainActor final class AppDelegate", start)
    delegate = delegate[:start] + delegate[end:]
    delegate = delegate.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    delegate = delegate.replace("        window.makeKeyAndOrderFront(nil)\n", "        window.orderBack(nil)\n", 1)
    offscreen = run / "AppDelegate.swift"
    offscreen.write_text(delegate)
    binary = run / "TeXeedMinimumWindowProbe"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *[p for p in sources if p != original],
                    offscreen, HERE / "Integration.swift", "-o", binary], check=True, timeout=180)

    home = run / "home"
    home.mkdir()
    project = run / "ResearchNote"
    shutil.copytree(REPO.parent / "examples/ResearchNote", project, ignore=shutil.ignore_patterns(".texeed"))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(run / "core"),
               TEXEED_MAC_BRIDGE=str(bridge), TEXEED_MINIMUM_PROJECT=str(project / "main.tex"))
    result = subprocess.run([binary], env=env, capture_output=True, text=True, timeout=45)
    (run / "native.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, end="")
        result.check_returncode()
    data = json.loads(result.stdout)
    (run / "native.json").write_text(json.dumps(data, indent=2) + "\n")
    print("PASS minimum frame, welcome controls, settings return, tutorial paging and workspace menu")


if __name__ == "__main__":
    main()
