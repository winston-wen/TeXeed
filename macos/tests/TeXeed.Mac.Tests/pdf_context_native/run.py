#!/usr/bin/env python3
"""Exercise TeXeed's native PDF and ordinary text context menus in offscreen windows."""

import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--measure-source-menus", action="store_true")
    parser.add_argument("--zoom-pdf", type=Path, help="Check PDF viewport anchors against this exact fixture")
    parser.add_argument("--vertical-crop", type=Path, help="Exercise the shared Windows crop fixtures")
    parser.add_argument("--gutters", type=Path, help="Check the exact Windows PDF fixture's viewport gutters")
    parser.add_argument("--before-gutters", action="store_true", help="Collect the same trace before viewport gutters")
    parser.add_argument("--autoscroll", type=Path, help="Replay middle-button autoscroll against this 60-page fixture")
    parser.add_argument("--before-autoscroll", action="store_true", help="Measure the same gestures before autoscroll support")
    parser.add_argument("--record-zoom", action="store_true", help="Record the old behavior before assertions")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/pdf-context-native")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    sources = evidence / "source"
    sources.mkdir()
    for path in args.source_dir.glob("*.swift"):
        if path.name != "AppDelegate.swift":
            shutil.copy2(path, sources)
    probe = evidence / "Probe"
    optimization = ["-O"] if args.measure_source_menus or args.zoom_pdf or args.gutters else []
    subprocess.run(["swiftc", *optimization, "-swift-version", "5", "-parse-as-library",
                    *map(str, sorted(sources.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)],
                   check=True, timeout=240)
    print(f"Evidence: {evidence}", flush=True)
    scenario = ["--measure-source-menus"] if args.measure_source_menus else []
    if args.zoom_pdf:
        scenario += ["--zoom-pdf", str(args.zoom_pdf.resolve())]
    if args.vertical_crop:
        scenario += ["--vertical-crop", str(args.vertical_crop.resolve())]
    if args.gutters:
        scenario += ["--gutters", str(args.gutters.resolve())]
    if args.before_gutters:
        scenario.append("--before-gutters")
    if args.autoscroll:
        scenario += ["--autoscroll", str(args.autoscroll.resolve())]
    if args.before_autoscroll:
        scenario.append("--before-autoscroll")
    if args.record_zoom:
        scenario.append("--record-zoom")
    result = subprocess.run([str(probe), str(evidence), *scenario], capture_output=True, text=True, timeout=45)
    log = result.stdout + result.stderr
    (evidence / "probe.log").write_text(log)
    print(log, end="")
    result.check_returncode()
    success = "PASS native PDF settings, pointer wheel and resize anchors" if args.zoom_pdf else "PASS native PDF and text context dispatch"
    if args.vertical_crop:
        success = "PASS native PDF vertical compression, crop settings, anchors and annotations"
    if args.autoscroll:
        success = "PASS native PDF middle-button autoscroll"
    if args.gutters:
        success = "PASS native PDF scroll gutters and reading anchors"
    if not args.measure_source_menus and success not in result.stdout:
        raise RuntimeError("Native context-menu probe exited before its success check")


if __name__ == "__main__":
    main()
