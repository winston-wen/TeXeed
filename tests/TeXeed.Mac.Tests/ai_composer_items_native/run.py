#!/usr/bin/env python3
"""Pair the native popup geometry, focus, and layout measurements against an earlier commit."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(source, binary):
    swift = sorted(path for path in source.glob("*.swift") if path.name != "AppDelegate.swift")
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-whole-module-optimization", "-parse-as-library",
                    *swift, HERE / "Probe.swift", "-o", binary], check=True, timeout=180)


def trial(binary, folder, bridge, baseline):
    project = folder / "project"
    project.mkdir(parents=True)
    env = dict(os.environ, TEXEED_HOME=str(folder / "home"), TEXEED_MAC_BRIDGE=str(bridge))
    result = subprocess.run([binary, project, *(["--baseline"] if baseline else [])], env=env,
                            capture_output=True, text=True, timeout=20)
    (folder / "native.json").write_text(result.stdout)
    (folder / "native.log").write_text(result.stderr)
    if result.returncode or "Unable to simultaneously satisfy constraints" in result.stderr:
        raise RuntimeError(result.stderr)
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="cf72fd18")
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos/ai-composer-items")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="paired-", dir=args.output.resolve()))
    reference = work / "reference"
    reference.mkdir()
    archive = subprocess.check_output(["git", "archive", args.baseline, str(SOURCES)], cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", reference], check=True, input=archive)
    print("Evidence:", work, flush=True)
    binary = {name:work / name for name in ("before","candidate")}
    with ThreadPoolExecutor(2) as pool:
        before = pool.submit(build, reference / SOURCES, binary["before"])
        after = pool.submit(build, ROOT / SOURCES, binary["candidate"])
        before.result()
        after.result()
    pairs = []
    for n in range(args.pairs + 1):
        order = list(binary) if n % 2 == 0 else reversed(binary)
        pair = {variant:trial(binary[variant], work / f"{n}-{variant}", args.bridge.resolve(), variant == "before")
                for variant in order}
        if n:
            pairs.append({name:result["measurement"] for name,result in pair.items()})
        else:
            (work / "geometry.json").write_text(json.dumps({name:result["sequence"] for name,result in pair.items()},
                                                           indent=2, ensure_ascii=False) + "\n")
    (work / "paired.json").write_text(json.dumps({"baseline":args.baseline,"settleMs":36,"pairs":pairs}, indent=2) + "\n")
    print("PASS native popup focus, frame and compare")


if __name__ == "__main__":
    main()
