#!/usr/bin/env python3
"""Measure the painted native AI composer footer with a fixed catalog and draft."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import io
import json
import os
from pathlib import Path
import sys
from statistics import median
import subprocess
import tarfile
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def compile_probe(source, binary, whole_module=False):
    files = sorted(file for file in source.glob("*.swift") if file.name != "AppDelegate.swift")
    flags = ["-whole-module-optimization"] if whole_module else []
    subprocess.run(["swiftc", "-swift-version", "5", "-O", *flags, "-parse-as-library", *files,
                    HERE / "Probe.swift", "-o", binary], check=True, timeout=180)


def trial(binary, folder, flags):
    folder.mkdir()
    home = folder / "home"
    home.mkdir()
    if "--viewport-layout" in flags or "--windows-fonts" in flags:
        local_fonts = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
        if local_fonts.is_dir():
            fonts = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
            fonts.parent.mkdir(parents=True)
            fonts.symlink_to(local_fonts, target_is_directory=True)
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home / "state"))
    result = subprocess.run([binary, folder, *flags], text=True, capture_output=True, timeout=45, env=env)
    (folder / "run.log").write_text(result.stderr)
    (folder / "native.json").write_text(result.stdout)
    if result.returncode or "Unable to simultaneously satisfy constraints" in result.stderr:
        raise RuntimeError(f"{folder}: {result.stderr}")
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="8dd4d54e")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--windows-fonts", action="store_true", help="verify the 876-point KUMA fixture with local Windows UI fonts")
    parser.add_argument("--before-binary", type=Path)
    parser.add_argument("--candidate-binary", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--viewport-layout", action="store_true")
    mode.add_argument("--keyboard-order", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-composer-footer")
    args = parser.parse_args()
    if args.windows_fonts:
        fonts = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
        if not all((fonts / name).is_file() for name in ("segoeui.ttf", "msyh.ttc")):
            parser.error("--windows-fonts requires local Segoe UI and Microsoft YaHei UI")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="native-"))
    print("Evidence:", run, flush=True)
    if args.viewport_layout and args.samples == 0:
        binary = args.candidate_binary or run / "candidate"
        if args.candidate_binary is None:
            compile_probe(ROOT / SOURCES, binary, whole_module=True)
        trial(binary, run / "viewport", ["--viewport-layout", "--capture"])
        return
    binaries = {"before": args.before_binary, "candidate": args.candidate_binary}
    if args.before_binary is None:
        reference = run / "reference"
        reference.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, str(SOURCES)), cwd=ROOT)
        with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
            tar.extractall(reference, filter="data")
    sources = {"before": run / "reference" / SOURCES, "candidate": ROOT / SOURCES}
    with ThreadPoolExecutor(2) as pool:
        tasks = []
        for variant in binaries:
            if binaries[variant] is None:
                binaries[variant] = run / variant
                tasks.append(pool.submit(compile_probe, sources[variant], binaries[variant], args.viewport_layout))
        for task in tasks:
            task.result()

    pairs = []
    for index in range(args.samples + 1):
        order = tuple(binaries) if index % 2 == 0 else tuple(reversed(binaries))
        pair = {}
        for variant in order:
            flags = ["--record-baseline"] if variant == "before" else []
            if args.windows_fonts:
                flags.append("--windows-fonts")
            if args.keyboard_order:
                flags.append("--keyboard-order")
                if variant == "candidate":
                    flags.append("--verify-order")
            elif args.viewport_layout:
                flags.append("--viewport-layout")
                if index == 0:
                    flags.append("--capture")
            elif index == 0:
                flags.append("--capture")
            else:
                flags.append("--timing-only")
            pair[variant] = trial(binaries[variant], run / f"{index}-{variant}", flags)
        if index:
            pairs.append(pair)
    output = {"baseline": args.baseline, "pixelScale": 4, "warmupPairs": 1, "settleMs": 36, "pairs": pairs}
    if args.keyboard_order:
        output["widths"] = [970, 520]
        output["settleMs"] = 0
    elif args.viewport_layout:
        output["panelSize"] = [780, 700]
        output["widths"] = [780, 650, 850, 440, 380]
    else:
        output["widths"] = [850, 540, 380, 260]
        output["captionWidths"] = [572, 490, 380, 520, 260]
    (run / "paired.json").write_text(json.dumps(output, ensure_ascii=False, indent=2) + "\n")
    for phase in (("open", "widen", "narrow") if pairs and not (args.viewport_layout or args.keyboard_order) else ()):
        for quantity in ("layoutMs", "settledMs", "liveBytes", "controls", "paneControls"):
            before = [pair["before"]["measurements"][phase][quantity] for pair in pairs]
            after = [pair["candidate"]["measurements"][phase][quantity] for pair in pairs]
            diffs = [new - old for old, new in zip(before, after)]
            print(f"{phase} {quantity}: {median(before)} → {median(after)}. Paired delta {median(diffs)}")
    if args.keyboard_order:
        print("PASS native composer and search keyboard order")
    elif args.viewport_layout:
        print("PASS native viewport, status rows, search, and draft")
    else:
        print("PASS native footer ink, icon targets, order, focus, draft and controls")


if __name__ == "__main__":
    main()
