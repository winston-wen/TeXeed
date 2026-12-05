#!/usr/bin/env python3
"""Compare AppKit's reading-selection serializer without opening a window or writing the pasteboard."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def compile_probe(sources, binary, baseline):
    flags = ["-D", "TEXEED_CLIPBOARD_BASELINE"] if baseline else []
    swift = [file for file in sorted(sources.glob("*.swift")) if file.name != "AppDelegate.swift"]
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *flags, *swift,
                    HERE / "Probe.swift", "-o", binary], check=True, timeout=180)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before-sources", type=Path)
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/ai-clipboard-native")
    parser.add_argument("--samples", type=int, default=1)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="clipboard-"))
    print(f"Evidence: {run}", flush=True)
    variants = [(args.sources, run / "candidate", False)]
    if args.before_sources:
        variants.insert(0, (args.before_sources, run / "before", True))
    for sources, executable, baseline in variants:
        compile_probe(sources, executable, baseline)

    results = {"before": [], "candidate": []}
    for index in range(args.samples):
        for _, binary, _ in (variants if index % 2 == 0 else reversed(variants)):
            result = subprocess.run([binary], capture_output=True, text=True, timeout=30)
            (run / f"{binary.name}-{index + 1}.log").write_text(result.stdout + result.stderr)
            if result.returncode:
                print(result.stderr, end="")
                result.check_returncode()
            results[binary.name].append(json.loads(result.stdout))
    (run / "native.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    print("PASS AppKit plain math serialization, stable source selection and citation payload")


if __name__ == "__main__":
    main()
