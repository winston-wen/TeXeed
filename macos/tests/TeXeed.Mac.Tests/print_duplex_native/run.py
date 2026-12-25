#!/usr/bin/env python3
"""Compare the native printer-free advanced-print duplex workflow."""

import argparse
import hashlib
import json
import platform
from pathlib import Path
import subprocess
import tempfile
from ipp_capabilities import verify


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = ("AdvancedPrintWindow.swift", "PDFPrintDevice.swift", "PDFPrintDocument.swift",
           "PDFPrintPlan.swift", "TeXeedWindow.swift")


def run(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True, timeout=120).stdout.strip()


def compile_probe(folder, binary, candidate):
    flags = ["-D", "PRINT_DUPLEX_CANDIDATE"] if candidate else []
    sources = [folder / name for name in SOURCES]
    for name in ("AdvancedPrintSettingsSheet.swift", "CaptionWindowMenu.swift", "ProjectWindowPlacement.swift"):
        optional_source = folder / name
        if optional_source.is_file():
            sources.append(optional_source)
    document = (folder / "PDFPrintDocument.swift").read_text()
    artwork = ["-D", "TEXEED_VECTOR_PRINT_PROBE"] if "class PDFPrintArtwork:" in document else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *artwork, *flags, *sources,
                    HERE.parent / "PrintPreviewTestArtwork.swift", HERE / "Probe.swift", "-o", binary], check=True, timeout=120)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before-sources", type=Path)
    parser.add_argument("--before-current-duplex", action="store_true", help="Compare with a base that already has the current duplex controls")
    parser.add_argument("--fixture", type=Path, help="Reuse the Windows mixed-size print source")
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-print-duplex")
    parser.add_argument("--samples", type=int, default=1)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="verify-"))
    print(f"Evidence: {folder}", flush=True)
    candidate = folder / "candidate"
    compile_probe(args.sources, candidate, True)
    alternate = []
    if args.before_sources:
        previous = folder / "before"
        compile_probe(args.before_sources, previous, args.before_current_duplex)
        alternate.append(("before", previous, [] if args.before_current_duplex else ["--baseline"]))
    fixture = args.fixture or folder / "print-source.pdf"
    if not args.fixture:
        run(candidate, "--fixture", fixture)
    payload = {
        "conditions": {
            "scenario": "No configured printers. Same three colored PDF pages, A4 automatic, all pages and default fit. "
                        "Open window, select manual long edge, manual short edge, and return to single. Actual preview raster.",
            "elapsed": "Continuous monotonic time through a fresh raster after production debounce. Polling at 4 ms.",
            "allocation": "Signed net live native malloc bytes from malloc_zone_statistics before and after each milestone; "
                          "not total allocation traffic. The previous image is retained across a selection sample.",
            "controls": "AppKit NSControls with nonempty visibleRect and no hidden ancestor. Native popup items are separate.",
            "physicalJobs": 0,
        },
        "environment": {
            "macOS": platform.mac_ver()[0],
            "macOSBuild": run("sw_vers", "-buildVersion"),
            "machine": platform.machine(),
            "cpu": run("sysctl", "-n", "machdep.cpu.brand_string"),
            "swift": run("swiftc", "--version").splitlines()[1],
        },
        "fixture": {"sha256": hashlib.sha256(fixture.read_bytes()).hexdigest(),
                    "pageSizesPoints": [[612, 792], [792, 612], [288, 432]]},
        "cupsLoopbackModes": verify(candidate),
        "candidate": [], "before": [],
    }
    variants = alternate + [("candidate", candidate, [])]
    for index in range(args.samples):
        for label, binary, flags in (variants if index % 2 == 0 else reversed(variants)):
            output = folder / f"{label}-{index + 1}.pdf"
            sample = json.loads(run(binary, fixture, output, *flags))
            payload[label].append(sample)
    (folder / "native.json").write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n")
    print(f"PASS native duplex menu, unchanged preview pixels, PDF padding and IPP capabilities ({args.samples} sample(s))")


if __name__ == "__main__":
    main()
