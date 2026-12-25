#!/usr/bin/env python3
"""Measure the same native long-draft edit and scroll with and without the line gutter."""

import argparse
import io
import json
import os
from pathlib import Path
import platform
import subprocess
import tarfile
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
BASELINE = "b21dee9"
PROBE = REPO / "tests/TeXeed.Mac.Tests/AIComposerNative.swift"


def compile_probe(root, binary, baseline=False):
    files = sorted(path for path in (root / SOURCES).glob("*.swift") if path.name != "AppDelegate.swift")
    flags = ["-D", "TEXEED_COMPOSER_BASELINE"] if baseline else []
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-parse-as-library", *flags,
                    *map(str, files), str(PROBE), "-o", str(binary)], check=True, timeout=180)


def run_probe(binary, bridge, folder, measure):
    project = folder / "project"
    project.mkdir(parents=True)
    (folder / "home").mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(folder / "home"), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(bridge))
    result = subprocess.run([binary, project, folder, *(["--measure"] if measure else [])],
                            env=env, text=True, capture_output=True, timeout=45)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"Native probe failed in {folder}: {result.stderr}")
    return json.loads(result.stdout) if measure else result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--baseline", default=BASELINE, help="Git ref used as the measured baseline")
    parser.add_argument("--pairs", type=int, default=5)
    args = parser.parse_args()
    report = args.output.resolve()
    report.parent.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=report.parent, prefix="composer-perf-"))
    print("Evidence:", run, flush=True)
    old = run / "baseline-git"
    old.mkdir()
    archive = subprocess.check_output(["git", "archive", args.baseline, str(SOURCES)], cwd=REPO)
    with tarfile.open(fileobj=io.BytesIO(archive)) as files:
        files.extractall(old, filter="data")
    binaries = {"baseline": run / "baseline", "candidate": run / "candidate"}
    compile_probe(old, binaries["baseline"], baseline=True)
    compile_probe(REPO, binaries["candidate"])
    bridge = args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    print(run_probe(binaries["candidate"], bridge, run / "visual", False), end="", flush=True)
    results = []
    for index in range(args.pairs + 1):
        order = tuple(binaries) if index % 2 else tuple(reversed(binaries))
        pair = {label: run_probe(binaries[label], bridge, run / f"{index}-{label}", True) for label in order}
        if index:
            results.append(pair)
    report.write_text(json.dumps({"baselineCommit": args.baseline, "macOS": platform.mac_ver()[0],
                                 "machine": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                                 "window": [420, 450], "pairs": results}, indent=2) + "\n")


if __name__ == "__main__":
    main()
