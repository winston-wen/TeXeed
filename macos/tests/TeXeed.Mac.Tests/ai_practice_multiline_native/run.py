#!/usr/bin/env python3
"""Compare painted native practice fields and replay the same values in the answer reader."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import io
import json
from pathlib import Path
import sys
import shutil
import subprocess
import tarfile
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
TIMINGS = ("layoutMs", "settledMs", "liveHeap", "controls")


def compile_probe(sources, binary, flags, probe):
    files = sorted(file for file in sources.glob("*.swift") if file.name != "AppDelegate.swift")
    subprocess.run(["swiftc", "-j", "6", "-swift-version", "5", "-O", "-parse-as-library", *flags, *files,
                    probe, "-o", binary], check=True, timeout=180)


def trial(binary, folder, flags):
    folder.mkdir()
    result = subprocess.run([binary, folder, *flags], text=True, capture_output=True, timeout=45)
    (folder / "native.json").write_text(result.stdout)
    (folder / "run.log").write_text(result.stderr)
    if result.returncode or "Unable to simultaneously satisfy constraints" in result.stderr:
        raise RuntimeError(f"{folder}: {result.stderr}")
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="d01edf8")
    parser.add_argument("--modern-baseline", action="store_true",
                        help="The baseline has the multiline ruler and can be switched between both themes")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-practice-multiline")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="native-"))
    print("Evidence:", run, flush=True)
    reference = run / "reference"
    reference.mkdir()
    archive = subprocess.check_output(mac_history.archive(args.baseline, str(SOURCES)), cwd=ROOT)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(reference, filter="data")
    candidate_sources = run / "current"
    shutil.copytree(ROOT / SOURCES, candidate_sources)
    probe = run / "Probe.swift"
    shutil.copy2(HERE / probe.name, probe)

    binaries = {variant: run / variant for variant in ("before", "candidate")}
    with ThreadPoolExecutor(2) as pool:
        before = pool.submit(compile_probe, reference / SOURCES, binaries["before"],
                             (["-D", "PRACTICE_AXIS_MODERN_BASELINE", "-D", "PRACTICE_AXIS_KUMA"] if args.modern_baseline else []), probe)
        candidate = pool.submit(compile_probe, candidate_sources, binaries["candidate"],
                                ["-D", "PRACTICE_AXIS_CANDIDATE", "-D", "PRACTICE_AXIS_WORKSPACE",
                                 "-D", "PRACTICE_AXIS_VECTOR", "-D", "PRACTICE_AXIS_KUMA"], probe)
        before.result()
        candidate.result()

    captures = {}
    pairs = []
    for index in range(args.samples + 1):
        order = tuple(binaries) if index % 2 == 0 else tuple(reversed(binaries))
        pair = {}
        for variant in order:
            flags = []
            if index == 0:
                flags.append("--capture")
                if variant == "candidate":
                    flags.append("--workspace")
            result = trial(binaries[variant], run / f"{index}-{variant}", flags)
            if index == 0:
                captures[variant] = result
            else:
                pair[variant] = [{key: row[key] for key in TIMINGS} for row in result]
        if index:
            pairs.append(pair)

    report = {"baseline": args.baseline, "windowsBaseline": "2235abb", "widths": [650, 320, 741], "pixelScale": 4,
              "settleMs": 32, "warmupPairs": 1, "captures": captures, "pairs": pairs}
    (run / "paired.json").write_text(json.dumps(report, ensure_ascii=False, separators=(",", ":")) + "\n")
    print("PASS native practice pixels, multiline draft, geometry, wrapping, and nested answer scroll")


if __name__ == "__main__":
    main()
