#!/usr/bin/env python3
"""Measure AppKit round-fold geometry and layout timing in both revisions."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import sys
import platform
import plistlib
import runpy
import shutil
from statistics import median
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
HARNESS = runpy.run_path(str(HERE.parent / "ai_practice_multiline_native" / "run.py"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="ea74a8b5")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--resize-only", action="store_true", help="Exclude entering the field editor and typing from timing")
    parser.add_argument("--no-window-order", action="store_true", help="Measure layout without ordering the window through WindowServer")
    parser.add_argument("--edge-open", action="store_true", help="Double-click partially visible and fully visible folded rows")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-fold-geometry")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="native-"))
    print("Evidence:", run, flush=True)

    import subprocess
    from concurrent.futures import ThreadPoolExecutor
    reference = run / "reference"
    reference.mkdir()
    source = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    archive = subprocess.check_output(mac_history.archive(args.baseline, str(source)), cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", reference], input=archive, check=True)
    binaries = {}
    for key in ("before", "candidate"):
        bundle = run / f"{key}.app" / "Contents"
        (bundle / "MacOS").mkdir(parents=True)
        binaries[key] = bundle / "MacOS" / "probe"
        fonts = bundle / "Resources/Assets/Fonts"
        fonts.mkdir(parents=True)
        shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
        (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "org.texeed.FoldGeometryProbe",
                                                           "CFBundlePackageType": "APPL", "CFBundleExecutable": "probe"}))
    probe = HERE / "Probe.swift"
    surface_flags = ["-D", "FOLD_NATIVE_SURFACES"]
    with ThreadPoolExecutor(2) as pool:
        before = pool.submit(HARNESS["compile_probe"], reference / source, binaries["before"],
                             surface_flags if args.edge_open else [], probe)
        candidate = pool.submit(HARNESS["compile_probe"], ROOT / source, binaries["candidate"],
                                surface_flags, probe)
        before.result()
        candidate.result()

    def replay(variant, name, capture=False):
        flags = ["--historical"] if variant == "before" else []
        if capture and not (args.resize_only or args.no_window_order or args.edge_open):
            flags.append("--capture")
        if args.resize_only:
            flags.append("--resize-only")
        if args.no_window_order or args.edge_open:
            flags.append("--no-window-order")
        if args.edge_open:
            flags.append("--edge-open")
        return HARNESS["trial"](binaries[variant], run / name, flags)

    captures = {key: replay(key, key + "-functional", True) for key in binaries}
    pairs = []
    for i in range(args.pairs + 1):
        order = tuple(binaries) if i % 2 == 0 else tuple(reversed(binaries))
        pair = {key: replay(key, f"{i:02}-{key}") for key in order}
        if i:
            section = "trials" if args.edge_open else "metrics"
            pairs.append({key: value[section] for key, value in pair.items()})
            print(f"Paired run {i}/{args.pairs}", flush=True)
    metrics = tuple(captures["candidate"]["metrics"])
    changes = {metric: median(x["candidate"][metric] - x["before"][metric] for x in pairs) for metric in metrics} if pairs else {}
    report = {"baseline": args.baseline, "windowsBaseline": "f7428158" if args.edge_open else "2235abb6",
              "probeSHA256": sha256(probe.read_bytes()).hexdigest(),
              "environment": {"macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                              "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                              "conditions": ("780 x 727 DIP dark reader, four frames through 750 ms after double-click"
                                             if args.edge_open else
                                             "Optimized AppKit probes, window out of viewport, 876 and 520 DIP reader, both themes, 60 ms settle")},
              "resizeOnly": args.resize_only, "windowOrdered": not (args.no_window_order or args.edge_open), "captures": captures,
              "pairedMedianChange": changes, "pairs": pairs}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print("PASS native round-fold geometry, ink, and live relayout", changes)


if __name__ == "__main__":
    main()
