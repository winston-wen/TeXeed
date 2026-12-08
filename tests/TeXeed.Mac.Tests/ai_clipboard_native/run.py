#!/usr/bin/env python3
"""Exercise the AppKit reading serializer and pasteboard types with isolated fixtures."""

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
    parser.add_argument("--clipboard-types", action="store_true", help="write the actual selection to a uniquely named pasteboard")
    parser.add_argument("--record-types", action="store_true", help="record the current pasteboard types without asserting plain text only")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="clipboard-"))
    print(f"Evidence: {run}", flush=True)
    variants = [(args.sources, run / "candidate", False)]
    if args.before_sources:
        variants.insert(0, (args.before_sources, run / "before", True))
    for sources, executable, baseline in variants:
        compile_probe(sources, executable, baseline and not args.clipboard_types)

    results = {"before": [], "candidate": []}
    warmups = 2 if args.clipboard_types and args.before_sources else 0
    for index in range(args.samples + warmups):
        for _, binary, baseline in (variants if index % 2 == 0 else reversed(variants)):
            flags = ["--clipboard-types"] if args.clipboard_types else []
            if args.clipboard_types and (baseline or args.record_types):
                flags.append("--record-types")
            result = subprocess.run([binary, *flags], capture_output=True, text=True, timeout=30)
            (run / f"{binary.name}-{index + 1}.log").write_text(result.stdout + result.stderr)
            if result.returncode:
                print(result.stderr, end="")
                result.check_returncode()
            if index >= warmups:
                results[binary.name].append(json.loads(result.stdout))
    (run / "native.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    print("PASS AppKit pasteboard types" if args.clipboard_types else
          "PASS AppKit plain math serialization, stable source selection and citation payload")


if __name__ == "__main__":
    main()
