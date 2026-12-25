#!/usr/bin/env python3
"""Check live project search against the original Windows fixture."""

import argparse
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SWIFT_SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(source, folder, optimized):
    folder.mkdir()
    frozen = folder / "source"
    shutil.copytree(source, frozen)
    delegate = frozen / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
                        .replace("        NSApp.activate(ignoringOtherApps: true)\n", ""))
    executable = folder / "TeXeedProjectSearchProbe"
    probe = folder / "Probe.swift"
    shutil.copyfile(HERE / "Probe.swift", probe)
    flags = ["-O"] if optimized else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *flags, *sorted(frozen.glob("*.swift")),
                    probe, "-o", executable], check=True, timeout=300)
    return executable


def execute(executable, folder, args, measured=False):
    folder.mkdir()
    project = folder / "project"
    project.mkdir()
    for name in ("main.tex", "other.tex", "extras/unlisted.tex"):
        (project / name).parent.mkdir(exist_ok=True)
        shutil.copyfile(args.fixture / name, project / name)
    another = folder / "another"
    another.mkdir()
    (another / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\n% other-project-needle\n\\end{document}\n")
    home = folder / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
    if measured:
        env["TEXEED_MEASURE_PROJECT_SEARCH"] = "1"
    result = subprocess.run([executable, project / "main.tex", another / "main.tex"], env=env,
                            capture_output=True, text=True, timeout=90)
    log = result.stdout + result.stderr
    (folder / "probe.log").write_text(log)
    print(log, end="", flush=True)
    result.check_returncode()
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", required=True, type=Path)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--source", type=Path, default=REPO / SWIFT_SOURCE)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-project-search")
    parser.add_argument("--measure", action="store_true")
    parser.add_argument("--baseline", default="a72f007")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="search-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    candidate = build(args.source, run / "candidate", args.measure)
    if not args.measure:
        execute(candidate, run / "fixture", args)
        return

    baseline_source = run / "baseline-source"
    baseline_source.mkdir()
    archive = subprocess.check_output(mac_history.archive(args.baseline, str(SWIFT_SOURCE)), cwd=REPO)
    subprocess.run(["tar", "-x", "-C", baseline_source], input=archive, check=True)
    baseline = build(baseline_source / SWIFT_SOURCE, run / "baseline", True)
    samples = {"before": [], "after": []}
    binaries = [("before", baseline), ("after", candidate)]
    for number in range(8):
        for variant, binary in (binaries if number % 2 == 0 else reversed(binaries)):
            stdout = execute(binary, run / f"{number}-{variant}", args, measured=True)
            if number:
                samples[variant].append(json.loads(stdout.splitlines()[0]))
    (run / "native.json").write_text(json.dumps(samples, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
