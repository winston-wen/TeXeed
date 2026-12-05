#!/usr/bin/env python3
"""Exercise the AppKit window, menu commands and sidebar on a ResearchNote copy."""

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
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-workspace-menu")
    parser.add_argument("--settings-only", action="store_true")
    parser.add_argument("--rename-only", action="store_true")
    args = parser.parse_args()
    bridge = args.bridge.resolve() if args.bridge else args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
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
    binary = run / "TeXeedWorkspaceProbe"
    probe = run / "Probe.swift"
    shutil.copy2(HERE / "Probe.swift", probe)
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *map(str, source.glob("*.swift")),
                    str(probe), "-o", str(binary)], check=True)

    home = run / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(run / "core"), TEXEED_MAC_BRIDGE=str(bridge))
    if args.rename_only:
        env["TEXEED_WORKSPACE_PROBE_RENAME"] = "1"
    if not args.settings_only:
        project = run / "ResearchNote"
        shutil.copytree(REPO / "examples/ResearchNote", project, ignore=shutil.ignore_patterns(".texeed"))
        env["TEXEED_WORKSPACE_PROBE"] = str(project / "main.tex")
    result = subprocess.run([binary, "--probe"], env=env, timeout=90, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    (run / "probe.log").write_text(result.stdout)
    print(result.stdout, end="")
    if result.returncode != 0 or "PASS workspace native probe complete" not in result.stdout:
        raise SystemExit(result.returncode or 1)


if __name__ == "__main__":
    main()
