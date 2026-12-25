"""Check the real in-place Markdown link and inline-code colors in both themes."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import runpy
from statistics import median
import subprocess
import tempfile
from time import monotonic, sleep

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = ROOT / "tests/performance-fixtures/markdown-inline-theme/inline.md"
BUILD = runpy.run_path(str(HERE / "run.py"))["build_probe"]


def sample(binary, bridge, home, warm_themes):
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home / "core"), TEXEED_MAC_BRIDGE=str(bridge))
    arguments = [binary, FIXTURE] + (["--warm-themes"] if warm_themes else [])
    output = subprocess.check_output(arguments, env=env, timeout=25)
    return json.loads(output)


def check_theme(result):
    for name, ink, background in (("dark", "F9CC6CFF", "403838FF"), ("light", "0969DAFF", "EAEEF2FF")):
        assert result[name]["link"] == ink and result[name]["code"] == background, (name, result[name])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--before")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--wait-file", type=Path, help="Wait for other local tests to finish before measuring")
    parser.add_argument("--reuse-binaries", type=Path, help="Reuse a run containing the same optimized probe binaries")
    parser.add_argument("--warm-themes", action="store_true", help="Measure after a dark–light round trip")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/markdown-inline-theme")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="theme-", dir=output))
    print("Evidence:", run, flush=True)
    bridge = args.bridge.resolve()
    sources = {"candidate": ROOT}
    if args.before:
        sources["before"] = run / "previous"
    if args.reuse_binaries:
        binaries = [(name, args.reuse_binaries / name / "MarkdownLiveProbe.app/Contents/MacOS/MarkdownLiveProbe")
                    for name in sources]
    else:
        if args.before:
            historical = sources["before"]
            historical.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.before, "src/TeXeed.Mac/Sources"), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", historical], input=archive, check=True)
        with ThreadPoolExecutor(max_workers=len(sources)) as workers:
            builds = {name: workers.submit(BUILD, source, run / name, "ThemeProbe.swift", ("-O", "-j", "4"), foreground=False)
                      for name, source in sources.items()}
            binaries = [(name, build.result()) for name, build in builds.items()]
    if args.wait_file:
        print("Ready for paired samples.", flush=True)
        deadline = monotonic() + 300
        while not args.wait_file.exists():
            if monotonic() > deadline:
                raise TimeoutError("Paired samples did not start")
            sleep(0.2)
    observations = []
    for index in range(args.pairs + 1 if args.before else 1):
        pair = {name: sample(binary, bridge, run / f"{index}-{name}", args.warm_themes)
                for name, binary in binaries[::(-1 if index % 2 else 1)]}
        check_theme(pair["candidate"])
        if index or not args.before:
            observations.append(pair)
    result = dict(before=args.before, fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(), warmThemes=args.warm_themes,
                  macOS=platform.mac_ver()[0], pairs=observations)
    if args.before:
        result["pairedMedian"] = {key: median(pair["candidate"][key] - pair["before"][key] for pair in observations)
                                  for key in ("syncMs", "settledMs", "netLiveHeap")}
    (run / "native.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print("PASS in-place Markdown link, code, source selection and theme switching", flush=True)


if __name__ == "__main__":
    main()
