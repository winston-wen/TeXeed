#!/usr/bin/env python3
"""Exercise the original Windows find/replace document through AppKit controls."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-source-find")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="find-"))
    sources = evidence / "sources"
    shutil.copytree(REPO / "src/TeXeed.Mac/Sources/TeXeedMac", sources)
    app = sources / "AppDelegate.swift"
    app.write_text(app.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
                   .replace("        NSApp.activate(ignoringOtherApps: true)\n", ""))
    executable = evidence / "TeXeedSourceSearchProbe"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *sorted(sources.glob("*.swift")),
                    HERE / "Probe.swift", "-o", executable], check=True, timeout=180)
    project = evidence / "project"
    project.mkdir()
    for name in ("main.tex", "other.tex"):
        shutil.copyfile(args.fixture / name, project / name)
    home = evidence / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(evidence / "core"),
               TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
    result = subprocess.run([executable, project / "main.tex"], env=env, text=True, capture_output=True, timeout=60)
    log = result.stdout + result.stderr
    (evidence / "probe.log").write_text(log)
    print(f"Evidence: {evidence}\n{log}", end="")
    result.check_returncode()


if __name__ == "__main__":
    main()
