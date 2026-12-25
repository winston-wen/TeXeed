#!/usr/bin/env python3
"""Exercise and measure PDFKit scroller rails in an inactive TeXeed preview."""

import argparse
from concurrent.futures import ThreadPoolExecutor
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
ROOT = HERE.parents[2]
SWIFT_SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(source, work):
    work.mkdir()
    files = sorted(str(path) for path in source.glob("*.swift") if path.name != "AppDelegate.swift")
    binary = work / "probe"
    subprocess.run(
        ["xcrun", "swiftc", "-O", "-swift-version", "5", "-parse-as-library",
         "-module-cache-path", str(work / "modules"), *files, HERE / "Probe.swift", "-o", binary],
        check=True,
    )
    return binary


def capture(binary, work, name, document, style, *, baseline=False, measure=False):
    flags = []
    if baseline:
        flags.append("--baseline")
    if measure:
        flags.append("--measure")
    if document.name == "short-page.pdf":
        flags.append("--single")
    environment = dict(os.environ, TEXEED_HOME=str(work / "core"))
    replay = subprocess.run([binary, document, style, *flags], env=environment, timeout=18,
                            capture_output=True, text=True)
    (work / (name + ".log")).write_text(replay.stdout + replay.stderr)
    replay.check_returncode()
    return json.loads(replay.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--before")
    parser.add_argument("--existing", type=Path, help="Use earlier baseline/probe and candidate/probe")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="pdf-scrollbar-", dir=args.output.resolve()))
    print(f"Evidence: {work}", flush=True)

    binaries = {}
    variants = {"candidate": ROOT / SWIFT_SOURCES}
    if args.before:
        archive = subprocess.check_output(mac_history.archive(args.before, SWIFT_SOURCES), cwd=ROOT)
        temp = work / "baseline-sources"
        temp.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", temp], input=archive, check=True)
        variants["baseline"] = temp / SWIFT_SOURCES
    if args.existing:
        binaries = {name: args.existing.resolve() / name / "probe" for name in variants}
    else:
        with ThreadPoolExecutor(max_workers=len(variants)) as builds:
            jobs = {name: builds.submit(build, source, work / name) for name, source in variants.items()}
            binaries = {name: job.result() for name, job in jobs.items()}
    if args.build_only:
        return

    fixture = args.fixtures.resolve() / "body-footer-60.pdf"
    if not args.before:
        short = fixture.with_name("short-page.pdf")
        for label, style, document in [("overlay", "overlay", fixture), ("legacy", "legacy", fixture),
                                       ("short", "overlay", short)]:
            capture(binaries["candidate"], work, label, document, style)
            print(f"PASS native PDF scrollbar {label}", flush=True)
        return

    results = []
    for pair in range(args.pairs + 1):
        order = list(binaries) if pair % 2 else list(reversed(binaries))
        results.append({
            name: capture(binaries[name], work, f"{pair}-{name}", fixture, "overlay",
                          baseline=name == "baseline", measure=True)
            for name in order
        })
        print(f"PASS native PDF scrollbar pair {pair}", flush=True)
    (work / "appkit.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
