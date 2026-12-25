#!/usr/bin/env python3
"""Verify the real Core Printing transport against a local PDF destination and a generic driver preset."""
import argparse
import base64
from hashlib import sha256
import json
from pathlib import Path
import sys
import platform
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = ROOT / "tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64"
DIGEST = "52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f"


def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Print fixture seam moved: {before}")
    return text.replace(before, after, 1)


def build(folder, revision):
    folder.mkdir()
    for name in ("PDFPrintDevice.swift", "PDFPrintDocument.swift", "PDFPrintPlan.swift"):
        file = SOURCE / name
        text = (ROOT / file).read_text() if revision is None else subprocess.check_output(
            ["git", "show", mac_history.source(f"{revision}:{file.as_posix()}")], cwd=ROOT, text=True)
        if name == "PDFPrintDevice.swift":
            text = replace_once(text,
                '        try PDFPrintSpoolJob.check(PMSessionSetDestination(session, settings, PMDestinationType(kPMDestinationPrinter), nil, nil), "选择打印输出")',
                '        try DriverNUpProbe.redirect(session: session, settings: settings)')
            stamp = '        return PDFPrintSpoolJob(info: info, profiles: profiles, session: session, settings: settings, formats: formats,'
            text = replace_once(text, stamp,
                '        try DriverNUpProbe.record(session: session, settings: settings, format: OpaquePointer(info.pmPageFormat()))\n' + stamp)
            text += """
@MainActor extension PDFPrintDevice {
    static func fixtureProfile(info: NSPrintInfo, request: PDFPrintPaperRequest) -> Profile {
        Profile(layout: .fallback(request), info: info)
    }
}
"""
        (folder / name).write_text(text)
    binary = folder / "probe"
    subprocess.run(["swiftc", "-O", "-j", "4", "-swift-version", "5", "-parse-as-library",
                    *sorted(folder.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=90)
    return binary


def trial(binary, fixture, directory, baseline=False, default=False):
    directory.mkdir()
    flags = (["--baseline"] if baseline else []) + (["--default-driver"] if default else [])
    run = subprocess.run([binary, fixture, directory, *flags], capture_output=True, text=True, timeout=25)
    (directory / "probe.log").write_text(run.stdout + run.stderr)
    if run.returncode:
        raise RuntimeError(f"{directory.name}: {run.stdout}{run.stderr}")
    result = json.loads(run.stdout)
    assert sha256(fixture.read_bytes()).hexdigest() == DIGEST, "The original source was changed"
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--samples", type=int, default=0)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-print-driver-nup")
    args = parser.parse_args()
    if args.samples < 0 or args.samples and not args.baseline:
        parser.error("paired measurement requires a baseline")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(folder, flush=True)
    fixture = folder / "original.pdf"
    fixture.write_bytes(base64.b64decode(FIXTURE.read_bytes(), validate=False))
    assert sha256(fixture.read_bytes()).hexdigest() == DIGEST, "The shared fixture has an unexpected digest"
    candidate = args.reuse_binaries / "candidate/probe" if args.reuse_binaries else build(folder / "candidate", None)
    variants = [("candidate", candidate)]
    if args.baseline:
        baseline = args.reuse_binaries / "baseline/probe" if args.reuse_binaries else build(folder / "baseline", args.baseline)
        variants.insert(0, ("baseline", baseline))
    functional = {label: {
        "driverFourUp": trial(exe, fixture, folder / f"{label}-driver-four", label == "baseline"),
        "driverDefault": trial(exe, fixture, folder / f"{label}-driver-default", label == "baseline", default=True),
    } for label, exe in variants}
    pairs = []
    for index in range(args.samples):
        order = variants if index % 2 == 0 else list(reversed(variants))
        pairs.append({label: trial(exe, fixture, folder / f"{index+1}-{label}", label == "baseline") for label, exe in order})
        print(f"Paired {index+1}/{args.samples}", flush=True)
    metrics = {}
    if pairs:
        for key in ("submissionMS", "netLiveHeap", "visibleControls"):
            metrics[key] = dict(baseline=median(pair["baseline"][key] for pair in pairs),
                                candidate=median(pair["candidate"][key] for pair in pairs),
                                pairedDelta=median(pair["candidate"][key] - pair["baseline"][key] for pair in pairs))
    evidence = dict(baselineRevision=args.baseline, fixtureSHA256=DIGEST, functional=functional,
                    pairs=pairs, medians=metrics, macOS=platform.mac_ver()[0], arch=platform.machine())
    (folder / "evidence.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    print(json.dumps(metrics or functional, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
