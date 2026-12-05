#!/usr/bin/env python3
"""Measure the painted native AI composer footer with a fixed catalog and draft."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import io
import json
from pathlib import Path
from statistics import median
import subprocess
import tarfile
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def compile_probe(source, binary):
    files = sorted(file for file in source.glob("*.swift") if file.name != "AppDelegate.swift")
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-parse-as-library", *files,
                    HERE / "Probe.swift", "-o", binary], check=True, timeout=180)


def trial(binary, folder, flags):
    folder.mkdir()
    result = subprocess.run([binary, folder, *flags], text=True, capture_output=True, timeout=45)
    (folder / "run.log").write_text(result.stderr)
    (folder / "native.json").write_text(result.stdout)
    if result.returncode or "Unable to simultaneously satisfy constraints" in result.stderr:
        raise RuntimeError(f"{folder}: {result.stderr}")
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="49f38d6")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-composer-footer")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="native-"))
    print("Evidence:", run, flush=True)
    reference = run / "reference"
    reference.mkdir()
    archive = subprocess.check_output(["git", "archive", args.baseline, str(SOURCES)], cwd=ROOT)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(reference, filter="data")
    sources = {"before": reference / SOURCES, "candidate": ROOT / SOURCES}
    binaries = {variant: run / variant for variant in sources}
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda variant: compile_probe(sources[variant], binaries[variant]), sources))

    pairs = []
    for index in range(args.samples + 1):
        order = tuple(binaries) if index % 2 == 0 else tuple(reversed(binaries))
        pair = {}
        for variant in order:
            flags = ["--record-baseline"] if variant == "before" else []
            if index == 0:
                flags.append("--capture")
            pair[variant] = trial(binaries[variant], run / f"{index}-{variant}", flags)
        if index:
            pairs.append(pair)
    output = {"baseline": args.baseline, "widths": [850, 380], "pixelScale": 4,
              "warmupPairs": 1, "settleMs": 36, "pairs": pairs}
    (run / "paired.json").write_text(json.dumps(output, ensure_ascii=False, indent=2) + "\n")
    for phase in ("open", "widen", "narrow"):
        for quantity in ("layoutMs", "settledMs", "liveBytes", "controls"):
            before = [pair["before"]["measurements"][phase][quantity] for pair in pairs]
            after = [pair["candidate"]["measurements"][phase][quantity] for pair in pairs]
            diffs = [new - old for old, new in zip(before, after)]
            print(f"{phase} {quantity}: {median(before)} → {median(after)}. Paired delta {median(diffs)}")
    print("PASS native footer ink, icon targets, order, focus, draft and controls")


if __name__ == "__main__":
    main()
