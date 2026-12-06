#!/usr/bin/env python3
"""Verify which workspace tab a real AppKit Command-W closes after docking a PDF."""
import argparse
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(out, revision):
    out.mkdir()
    binary = out / "TeXeedDockFocusProbe"
    if revision:
        archive = subprocess.check_output(["git", "archive", revision, str(SWIFT)], cwd=REPO)
        subprocess.run(["tar", "-x", "-C", out], input=archive, check=True)
        path = out / SWIFT
    else:
        path = out / "source"
        shutil.copytree(REPO / SWIFT, path)
    delegate = path / "AppDelegate.swift"
    code = delegate.read_text()
    start = code.index("@main struct TeXeedMain")
    end = code.index("@MainActor final class AppDelegate")
    code = (code[:start] + code[end:]).replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    delegate.write_text(code)
    subprocess.run(["xcrun", "swiftc", "-O", "-j6", "-swift-version", "5", "-parse-as-library",
                    *sorted(path.glob("*.swift")), HERE / "DockDrag.swift", HERE / "FocusProbe.swift", "-o", binary],
                   check=True)
    return binary


def fixture(folder):
    folder.mkdir(parents=True)
    root = folder / "fixture"
    root.mkdir()
    for letter, count in (("alpha", 1), ("beta", 2)):
        pages = "\\newpage\n".join(f"PDF article-{letter} page {page}. Some visible printed text.\n"
                                   for page in range(1, count + 1))
        (root / f"article-{letter}.tex").write_text("\\documentclass{article}\n\\begin{document}\n" +
                                                 pages + "\\end{document}\n")
    return root / "article-alpha.tex"


def probe(binary, source, bridge, flag="", logfile="run.log"):
    folder = source.parent.parent
    home = folder / "home"
    home.mkdir(exist_ok=True)
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    result = subprocess.run([binary, "--probe", source, *([flag] if flag else [])], env=env, timeout=55,
                            capture_output=True, text=True)
    log = result.stdout + result.stderr
    (folder / logfile).write_text(log)
    print(log, end="", flush=True)
    result.check_returncode()


def compare(rows):
    metrics = ("dropMs", "settledMs", "heapChange", "controls", "closeMs", "closeHeapChange", "controlsAfterClose")
    return {metric: {version: statistics.median(row[version][metric] for row in rows)
                     for version in rows[0]} for metric in metrics}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/native-dock-focus")
    parser.add_argument("--previous", help="Build and test an exact prior revision")
    parser.add_argument("--rounds", type=int, default=0)
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--previous-probe", type=Path)
    parser.add_argument("--basic", action="store_true")
    parser.add_argument("--same-target", action="store_true",
                        help="Compare both versions' dock close button and the candidate's Command-W on the same PDF")
    args = parser.parse_args()
    bridge = args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    if not bridge.is_file():
        parser.error(f"Compiled Mac bridge is missing at {bridge}")
    if args.rounds and not (args.previous or args.previous_probe):
        parser.error("Paired timing needs an exact previous revision or an already built previous probe")
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print(out, flush=True)
    candidate = args.candidate_probe or build(out / "new-binary", None)
    previous = args.previous_probe or (build(out / "old-binary", args.previous) if args.previous else None)
    if args.rounds:
        rows = []
        for index in range(args.rounds + 1):
            if args.same_target:
                cases = [("previousButton", previous, "--close-button"), ("candidateButton", candidate, "--close-button"),
                         ("candidateKey", candidate, "")]
                offset = index % len(cases)
                cases = cases[offset:] + cases[:offset]
            else:
                cases = [("previous", previous, "--previous"), ("candidate", candidate, "")]
                if index % 2 == 0:
                    cases.reverse()
            timings = {}
            for name, binary, flag in cases:
                source = fixture(out / f"{index:02}-{name}")
                probe(binary, source, bridge, flag)
                timings[name] = json.loads((source.parent / "focus.json").read_text())
            if index:
                rows.append(timings)
        (out / "comparison.json").write_text(json.dumps({"pairs": rows, "medians": compare(rows)}, indent=2))
        print(json.dumps(compare(rows), indent=2), flush=True)
        return
    if previous:
        probe(previous, fixture(out / "previous"), bridge, "--previous")
    probe(candidate, fixture(out / "new"), bridge)
    if not args.basic:
        probe(candidate, fixture(out / "flows"), bridge, "--flows")
        reopened = fixture(out / "reopen")
        probe(candidate, reopened, bridge, "--persist", "persist.log")
        probe(candidate, reopened, bridge, "--reopen", "reopen.log")


if __name__ == "__main__":
    main()
