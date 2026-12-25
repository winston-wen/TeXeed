#!/usr/bin/env python3
"""Compare the native focus after invalid page setup in an offscreen print sheet."""

import argparse
import hashlib
import json
from pathlib import Path
import sys
import platform
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
SOURCES = (
    "AdvancedPrintSettingsSheet.swift", "AdvancedPrintWindow.swift", "CaptionWindowMenu.swift",
    "PDFPrintDevice.swift", "PDFPrintDocument.swift", "PDFPrintPlan.swift", "ProjectWindowPlacement.swift",
    "TeXeedWindow.swift",
)
FIXTURE_SHA = "52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f"


def replace_once(text, original, updated):
    if text.count(original) != 1:
        raise ValueError(f"Probe seam changed: {original}")
    return text.replace(original, updated, 1)


def compile_probe(binary, revision=None):
    directory = binary.parent / f"{binary.name}-source"
    directory.mkdir()
    for name in SOURCES:
        path = SOURCE / name
        text = (ROOT / path).read_text() if revision is None else subprocess.check_output(
            ["git", "show", mac_history.source(f"{revision}:{path.as_posix()}")], cwd=ROOT, text=True)
        if name == "AdvancedPrintWindow.swift":
            text = replace_once(text, "        realWindow.center()",
                                "        realWindow.setFrameOrigin(NSPoint(x: -3500, y: 60))")
            text = replace_once(text, "        let selected = device.titleOfSelectedItem ?? NSPrintInfo.shared.printer.name\n"
                                      "        let names = NSPrinter.printerNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }",
                                "        let selected = \"\"\n        let names = [String]()")
            panel = "            let panel = NSSavePanel()"
            text = replace_once(text, panel, """            if let destination = PageSetupFocusProbe.exportDestination {
                writeExport(to: destination, source: source, faces: output, settings: settings)
                return
            }
""" + panel)
        if name == "TeXeedWindow.swift":
            marker = "class TeXeedWindow: NSWindow {"
            text = replace_once(text, marker, marker + """
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        alphaValue = 0
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var isKeyWindow: Bool { title == "页面设置" || super.isKeyWindow }
""")
        (directory / name).write_text(text)
    document = (directory / "PDFPrintDocument.swift").read_text()
    artwork = ["-D", "TEXEED_VECTOR_PRINT_PROBE"] if "class PDFPrintArtwork:" in document else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *artwork, "-O", "-j", "4",
                    *sorted(directory.glob("*.swift")), HERE.parent / "PrintPreviewTestArtwork.swift", HERE / "Probe.swift", "-o", binary], check=True, timeout=120)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-print-page-setup-focus")
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--baseline-only", action="store_true")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--geometry", action="store_true")
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    if args.pairs < 0 or ((args.pairs or args.baseline_only) and not args.baseline) or (args.pairs and args.baseline_only):
        parser.error("supply a baseline revision for comparison")
    if args.geometry and (args.baseline or args.pairs):
        parser.error("paper geometry replay is separate from the paired focus benchmark")
    fixture = args.fixture.resolve()
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != FIXTURE_SHA:
        parser.error("the fixture differs from the shared Windows three-page PDF")
    args.output.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="setup-focus-", dir=args.output.resolve()))
    print(f"Evidence: {root}", flush=True)
    binaries = args.reuse_binaries or root
    versions = ["baseline"] if args.baseline else []
    if not args.baseline_only:
        versions.append("candidate")
    if not args.reuse_binaries:
        for version in versions:
            compile_probe(binaries / version, args.baseline if version == "baseline" else None)

    def run(version, label, formal=False):
        flags = (["--baseline"] if version == "baseline" else []) + (["--formal"] if formal else [])
        if args.geometry:
            flags += ["--geometry", str(root / "layout.pdf")]
        result = subprocess.run([binaries / version, fixture, *flags], capture_output=True, text=True, timeout=30)
        (root / f"{label}-{version}.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return json.loads(result.stdout)

    observations = {
        "baselineRevision": args.baseline,
        "fixtureSHA256": FIXTURE_SHA,
        "macOS": platform.mac_ver()[0],
        "macOSBuild": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
        "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "scenario": "Open a native Page Setup sheet with no printer, set Custom Width to 24 mm, "
                    "select the last digit, and dispatch native Return. Compare validation, text focus and "
                    "correction with the next key. Net live malloc counts the sheet's validation layout "
                    "and later settlement after 115 ms.",
        "function": {version: run(version, "function") for version in versions},
    }
    if args.pairs:
        for version in versions:
            run(version, "warmup", formal=True)
        pairs = []
        for index in range(args.pairs):
            order = versions if index % 2 == 0 else versions[::-1]
            pairs.append({version: run(version, f"pair-{index+1}", formal=True) for version in order})
        observations["warmupPairs"] = 1
        observations["sampleOrder"] = [versions if index % 2 == 0 else versions[::-1] for index in range(args.pairs)]
        observations["pairs"] = pairs
        observations["medians"] = {
            name: {
                metric: statistics.median(
                    sample[name][metric] if name != "pairedDelta"
                    else sample["candidate"][metric] - sample["baseline"][metric]
                    for sample in pairs)
                for metric in ("dispatchMilliseconds", "netLiveMallocBytes")
            }
            for name in (*versions, "pairedDelta")
        }
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != FIXTURE_SHA:
        raise RuntimeError("Page Setup modified the original source PDF")
    if args.geometry and ("paperGeometry" not in observations["function"]["candidate"] or not (root / "layout.pdf").is_file()):
        raise RuntimeError("The geometry probe did not export the local PDF")
    (root / "observations.json").write_text(json.dumps(observations, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(observations.get("medians", observations["function"]), indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
