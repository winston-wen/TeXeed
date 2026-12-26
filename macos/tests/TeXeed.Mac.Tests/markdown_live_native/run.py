#!/usr/bin/env python3
"""Open the same BOM/CRLF fixture as the Windows MarkdownDocument native test in AppKit."""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys
import plistlib
import runpy
import shutil
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history
from native_ci import compile_flags

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT_SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build_probe(root, result, probe_name, flags=(), *, foreground=True):
    sources = result / "sources"
    shutil.copytree(root / SWIFT_SOURCE, sources)
    delegate = sources / "AppDelegate.swift"
    source = delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
    if not foreground:
        source = source.replace("        NSApp.activate(ignoringOtherApps: true)\n", "")
    delegate.write_text(source)
    bundle = result / "MarkdownLiveProbe.app"
    executable = bundle / "Contents/MacOS/MarkdownLiveProbe"
    executable.parent.mkdir(parents=True)
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.MarkdownLiveProbe",
        "CFBundleExecutable": "MarkdownLiveProbe", "CFBundlePackageType": "APPL",
    }))
    shutil.copytree(ROOT / "prototypes/ai-chat-v02/vendor/katex", bundle / "Contents/Resources/katex")
    files = sorted(sources.glob("*.swift")) + [HERE / probe_name]
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", *flags,
                    *compile_flags(files, result), *files, "-o", executable], check=True)
    return executable


def prepare_sample(result, bridge, *, image_fallback=False):
    fixture = runpy.run_path(str(ROOT / "tests/performance-baselines/macos-markdown-20261205/run.py"))
    document = result / fixture["SAMPLE"]
    source = fixture["load_fixture"]()
    if image_fallback:
        source += ("\r\n![本地坏图](missing-parity.png)\r\n\r\n正文前 ![内联坏图](missing-inline.png) 正文后\r\n\r\n"
                   "![远程图片](https://invalid.example/parity.png)\r\n").encode("utf-8")
    document.write_bytes(source)
    (result / "sample.png").write_bytes(base64.b64decode(fixture["IMAGE"]))
    home = result / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(result / "core"), TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    return document, env


def measure(result, revision, bridge, dotnet, rounds, *, image_fallback=False):
    historical = result / "previous"
    historical.mkdir()
    historical = mac_history.export_build(revision, historical)
    out = historical / "bridge"
    old_bridge = out / "TeXeed.Mac.Bridge"
    old_flags = ("-O",) if image_fallback else ("-O", "-DPREVIOUS_MARKDOWN")
    with ThreadPoolExecutor(max_workers=3) as pool:
        old_build = pool.submit(build_probe, historical, historical, "PerformanceProbe.swift", old_flags)
        new_build = pool.submit(build_probe, ROOT, result, "PerformanceProbe.swift", ("-O",))
        old_dotnet = pool.submit(subprocess.run, [dotnet, "build", "src/TeXeed.Mac.Bridge/TeXeed.Mac.Bridge.csproj",
                                                "-c", "Release", "-r", "osx-arm64", "-o", out], cwd=historical, check=True)
        binaries = [("previous", old_build.result(), old_bridge), ("live", new_build.result(), bridge)]
        old_dotnet.result()
    rows = []
    fixture_hash = None
    for index in range(rounds + 2):
        for name, executable, backend in (binaries if index % 2 == 0 else reversed(binaries)):
            sample = result / f"{index + 1:02}-{name}"
            sample.mkdir()
            file, env = prepare_sample(sample, backend, image_fallback=image_fallback)
            if fixture_hash is None:
                fixture_hash = hashlib.sha256(file.read_bytes()).hexdigest()
            observed = json.loads(subprocess.check_output([executable, file], env=env, timeout=35))
            rows.append(dict(observed, candidate=name, round=index + 1, warmup=index < 2))
    medians = {name: {key: round(statistics.median(row[key] for row in rows if row["candidate"] == name and not row["warmup"]), 2)
                      for key in observed} for name, _, _ in binaries}
    summary = {"baselineCommit": revision, "fixtureSHA256": fixture_hash,
               "swift": subprocess.check_output(["xcrun", "swiftc", "--version"], text=True).splitlines()[0],
               "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
               "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
               "dotnet": subprocess.check_output([dotnet, "--version"], text=True).strip(), "medians": medians, "samples": rows}
    (result / "performance.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(medians, ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/markdown-live-native")
    parser.add_argument("--table-focus", action="store_true", help="Run the focused native table view regression")
    benchmark = parser.add_mutually_exclusive_group()
    benchmark.add_argument("--benchmark", metavar="BASELINE", help="Compare Markdown open/edit with the earlier separate preview")
    benchmark.add_argument("--benchmark-native", metavar="BASELINE", help="Compare two native builds with local and remote image fallbacks")
    parser.add_argument("--dotnet", default="dotnet")
    parser.add_argument("--rounds", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    result = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", result, flush=True)
    if revision := args.benchmark or args.benchmark_native:
        if args.rounds < 1:
            parser.error("--rounds must be at least one")
        measure(result, revision, args.bridge, args.dotnet, args.rounds, image_fallback=args.benchmark_native is not None)
        return
    executable = build_probe(ROOT, result, "TableProbe.swift" if args.table_focus else "Probe.swift")
    document, environment = prepare_sample(result, args.bridge, image_fallback=not args.table_focus)
    flags = []
    if not args.table_focus:
        shutil.copytree(ROOT.parent / "examples/ResearchNote", result / "ResearchNote", ignore=shutil.ignore_patterns(".texeed"))
        flags.append("--command-state")
    subprocess.run([executable, document, *flags], env=environment, check=True, timeout=45)


if __name__ == "__main__":
    main()
