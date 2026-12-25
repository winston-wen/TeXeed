#!/usr/bin/env python3
"""Replay Advanced Print keyboard submission with the shared three-page PDF."""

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
SOURCE_PATH = Path("src/TeXeed.Mac/Sources/TeXeedMac")
SOURCES = (
    "AdvancedPrintSettingsSheet.swift", "AdvancedPrintWindow.swift",
    "CaptionWindowMenu.swift", "PDFPrintDevice.swift", "PDFPrintDocument.swift",
    "PDFPrintPlan.swift", "ProjectWindowPlacement.swift", "TeXeedWindow.swift",
)
SHARED_DIGEST = "52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f"
QUEUE = "TeXeed Test Sink"


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Probe seam changed: {old}")
    return text.replace(old, new, 1)


def compile_probe(output, revision=None, probe_file=HERE / "Probe.swift", capture_export=False):
    source_folder = output.parent / f"{output.name}-sources"
    source_folder.mkdir()
    for name in SOURCES:
        source = SOURCE_PATH / name
        text = (ROOT / source).read_text() if revision is None else subprocess.check_output(
            ["git", "show", mac_history.source(f"{revision}:{source.as_posix()}")], cwd=ROOT, text=True)
        if name == "AdvancedPrintWindow.swift":
            text = replace_once(text, "        realWindow.center()",
                                "        realWindow.setFrameOrigin(NSPoint(x: -3500, y: 60))")
            text = replace_once(text, "        let selected = device.titleOfSelectedItem ?? NSPrintInfo.shared.printer.name\n"
                                      "        let names = NSPrinter.printerNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }",
                                f'        let selected = "{QUEUE}"\n        let names = [selected]')
            before_transport = text.index("        let job = try PDFPrintDevice.job(")
            after_transport = text.index("\n    }\n\n    private func confirmManualDuplex", before_transport)
            text = (text[:before_transport] +
                    "        try await PrintShortcutProbe.record(source: source, faces: faces, settings: settings)" +
                    text[after_transport:])
            if capture_export:
                text = replace_once(text, "            let panel = NSSavePanel()",
                                    "            if let destination = PrintShortcutProbe.exportDestination() {\n"
                                    "                writeExport(to: destination, source: source, faces: output, settings: settings)\n"
                                    "                return\n"
                                    "            }\n"
                                    "            let panel = NSSavePanel()")
        elif name == "PDFPrintDevice.swift":
            queue_lookup = "        guard let printer = NSPrinter(name: name) else { return nil }"
            text = replace_once(text, queue_lookup, f'        if name == "{QUEUE}" {{ return nil }}\n' + queue_lookup)
            profile_lookup = '        guard let printer = NSPrinter(name: name) else { throw PDFPrintIssue(message: "所选打印机不可用。") }'
            text = replace_once(text, profile_lookup,
                                f'        if name == "{QUEUE}" {{ return Profile(layout: .fallback(request), info: NSPrintInfo(dictionary: [:])) }}\n'
                                + profile_lookup)
        elif name == "TeXeedWindow.swift":
            marker = "class TeXeedWindow: NSWindow {"
            text = replace_once(text, marker, marker + """
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        alphaValue = 0
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
""")
        (source_folder / name).write_text(text)
    document = (source_folder / "PDFPrintDocument.swift").read_text()
    artwork = ["-D", "TEXEED_VECTOR_PRINT_PROBE"] if "class PDFPrintArtwork:" in document else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *artwork, "-O", "-j", "6",
                    *sorted(source_folder.glob("*.swift")), HERE.parent / "PrintPreviewTestArtwork.swift", probe_file, "-o", output],
                   check=True, timeout=120)


def trial(binary, destination, fixture, *, baseline, formal):
    destination.mkdir()
    flags = (["--baseline"] if baseline else []) + (["--formal"] if formal else [])
    run = subprocess.run([binary, fixture, destination, *flags], capture_output=True, text=True, timeout=35)
    (destination / "run.log").write_text(run.stdout + run.stderr)
    if run.returncode:
        raise RuntimeError(f"{destination.name} exited {run.returncode}\n{run.stdout}{run.stderr}")
    return json.loads(run.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-print-submit-shortcut")
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    if args.pairs < 0 or (args.pairs and not args.baseline):
        parser.error("paired measurement requires --baseline")
    fixture = args.fixture.resolve()
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != SHARED_DIGEST:
        parser.error("the fixture differs from the shared Windows three-page PDF")
    args.output.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="print-shortcut-", dir=args.output))
    print(f"Evidence: {root}", flush=True)
    binary_root = args.reuse_binaries or root
    versions = ["candidate"]
    if args.baseline:
        versions.insert(0, "baseline")
    if not args.reuse_binaries:
        for version in versions:
            compile_probe(binary_root / version, args.baseline if version == "baseline" else None)

    def run(version, label, formal=False):
        return trial(binary_root / version, root / f"{label}-{version}", fixture,
                     baseline=version == "baseline", formal=formal)

    observations = {
        "baselineRevision": args.baseline,
        "fixtureSHA256": SHARED_DIGEST,
        "hardware": platform.machine(),
        "macOS": platform.mac_ver()[0],
        "macOSBuild": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
        "scenario": "Native transparent owner and print sheet, local tested key and target-action routing. "
                    "Same three-page PDF, range 3,1, A4, 18 pt margins, one-sided. "
                    "The real planner and PDF writer stage files in temporary directories with no system spool calls.",
        "function": {version: run(version, "function") for version in versions},
    }
    if args.pairs:
        for version in versions:
            run(version, "warmup", formal=True)
        paired = []
        for index in range(args.pairs):
            order = versions if index % 2 == 0 else versions[::-1]
            paired.append({version: run(version, f"pair-{index + 1}", formal=True) for version in order})
        metrics = ("dispatchMilliseconds", "startedMilliseconds", "stagedAndPreviewMilliseconds", "netLiveMallocBytes")
        observations["sampleOrder"] = ["baseline first" if index % 2 == 0 else "candidate first" for index in range(args.pairs)]
        observations["warmupPairs"] = 1
        observations["pairs"] = paired
        observations["median"] = {
            name: {metric: statistics.median(sample[name][metric] if name != "pairedDelta"
                                            else sample["candidate"][metric] - sample["baseline"][metric] for sample in paired)
                   for metric in metrics}
            for name in (*versions, "pairedDelta")
        }
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != SHARED_DIGEST:
        raise RuntimeError("The source PDF was changed")
    (root / "observations.json").write_text(json.dumps(observations, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(observations.get("median", observations["function"]), indent=2))


if __name__ == "__main__":
    main()
