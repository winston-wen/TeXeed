#!/usr/bin/env python3
"""Exercise the real AppKit workspace's native tab drag destinations in an isolated project."""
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
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-tab-drag")
    args = parser.parse_args()
    bridge = args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    if not bridge.is_file():
        parser.error(f"Missing compiled bridge: {bridge}")

    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    source = run / "source"
    source.mkdir()
    for original in sorted(args.sources.glob("*.swift")):
        if original.name == "AppDelegate.swift":
            code = original.read_text()
            start = code.index("@main struct TeXeedMain")
            end = code.index("@MainActor final class AppDelegate")
            (source / original.name).write_text(code[:start] + code[end:])
        else:
            shutil.copy2(original, source / original.name)
    binary = run / "TeXeedTabDragProbe"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *map(str, source.glob("*.swift")),
                    str(HERE / "Probe.swift"), "-o", str(binary)], check=True)
    home = run / "home"
    home.mkdir()
    project = run / "DockProject"
    project.mkdir()
    for index, letter in enumerate(("article-alpha", "article-beta", "article-gamma"), 1):
        content = "\\newpage\n".join(f"PDF {letter} page {page}. Some visible printed text.\n"
                                     for page in range(1, index + 1))
        (project / f"{letter}.tex").write_text("\\documentclass{article}\n\\begin{document}\n"
                                             + content + "\\end{document}\n")
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(run / "core"),
               TEXEED_MAC_BRIDGE=str(bridge))
    print("Evidence:", run, flush=True)
    subprocess.run([binary, "--probe", project], env=env, check=True, timeout=180)
    if not (project / "verified").is_file():
        raise RuntimeError("The native app process ended before verifying the drag workflow")
    subprocess.run([binary, "--probe", project, "--reopen"], env=env, check=True, timeout=70)
    if not (project / "reopened").is_file():
        raise RuntimeError("The fresh app process ended before verifying restored tabs")


if __name__ == "__main__":
    main()
