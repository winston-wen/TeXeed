#!/usr/bin/env python3
"""Exercise missing-output print commands in an ordered-out AppKit workspace."""

import argparse
from base64 import b64decode
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import shutil
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
PDF = REPO / "tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64"
TEX = b"\\documentclass{article}\n\\begin{document}\nMissing print output fixture.\n\\end{document}\n"
MARKDOWN = b"# Standalone Markdown\n\nThe print command keeps this text open.\n"


def build(folder, revision=None):
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCES)), cwd=REPO)
        subprocess.run(["tar", "-xf", "-", "-C", folder], input=archive, check=True)
    else:
        shutil.copytree(REPO / SOURCES, folder / SOURCES)
    sources = folder / SOURCES
    delegate = sources / "AppDelegate.swift"
    code = delegate.read_text()
    first = code.index("@main struct TeXeedMain")
    last = code.index("@MainActor final class AppDelegate", first)
    code = code[:first] + code[last:]
    code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "")
    code = code.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "")
    start = code.index("    private func present(_ error: Error) {")
    end = code.index("\n    }", start)
    code = code[:start] + """    private func present(_ error: Error) {
        MissingPrintCapture.error = error as NSError""" + code[end:]
    delegate.write_text(code + """
extension AppDelegate {
    var missingPrintState: Workspace { state }
    func missingPrintPreview(_ path: String) -> PDFPreview? { previewForEntry(path) }
    func missingPrintWaitForPersistence() async { await persistenceTask?.value }
}
""")
    printing = sources / "AdvancedPrintWindow.swift"
    code = printing.read_text()
    binding = "        let printWindow = AdvancedPrintWindow(source: source, asSheet: owner != nil)"
    start = code.index(binding)
    end = code.index("    static func open(url: URL", start)
    printing.write_text(code[:start] + """        MissingPrintCapture.source = source
        if MissingPrintCapture.makeController {
            MissingPrintCapture.controller = AdvancedPrintWindow(source: source, asSheet: owner != nil)
        }
    }

""" + code[end:] + """
extension AdvancedPrintWindow {
    var missingPrintPageLabel: String { scope[PDFPrintScope.currentPage.rawValue].title }
    var missingPrintRegionEnabled: Bool { scope[PDFPrintScope.visibleRegion.rawValue].isEnabled }
    var missingPrintRasterReady: Bool { preview.image != nil }
    func missingPrintAwaitRaster() async { await imageUpdate?.value }
}
""")
    binary = folder / "probe"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j", "4",
                    *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=220)
    return binary


def sample(folder, binary, bridge, *, before=False, measure=False):
    pdf_bytes = b64decode(PDF.read_bytes())
    projects = folder / "--projects"
    fixtures = {
        "empty/main.tex": TEX,
        "markdown/note.md": MARKDOWN,
        "loaded/main.tex": TEX,
        "loaded/.texeed/preview/entry-" + sha256(b"main.tex").hexdigest()[:16] + "/main.pdf": pdf_bytes,
    }
    for path, content in fixtures.items():
        file = projects / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(content)
    home = folder / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(bridge.resolve(strict=True)))
    flags = (["--before"] if before else []) + (["--measure"] if measure else [])
    # The app treats positional arguments that do not start with a dash as documents to open.
    proc = subprocess.run([binary.resolve(), projects.name, *flags], cwd=folder, env=env,
                          capture_output=True, text=True, timeout=45)
    (folder / "probe.log").write_text(proc.stdout + proc.stderr)
    if proc.returncode:
        print(proc.stderr, flush=True)
        proc.check_returncode()
    assert all((projects / path).read_bytes() == data for path, data in fixtures.items())
    return dict(json.loads(proc.stdout), hashes={path.split("/")[0] if not path.endswith(".pdf") else "pdf": sha256(data).hexdigest()
                                               for path, data in fixtures.items()}, fixtureUnchanged=True)


def paired(folder, baseline, candidate, bridge, revision, pairs):
    variants = [("before", baseline, True), ("candidate", candidate, False)]
    samples = []
    for index in range(pairs + 2):
        for label, binary, before in (variants if index % 2 == 0 else reversed(variants)):
            target = folder / f"{index + 1:02}-{label}"
            target.mkdir()
            result = sample(target, binary, bridge, before=before, measure=True)
            samples.append(dict(result["measurements"], variant=label, round=index + 1, warmup=index < 2))
    measured = [{row["variant"]: row for row in samples if row["round"] == i} for i in range(3, pairs + 3)]
    summaries = {
        label: {metric: round(median(p[label][metric] for p in measured), 3) for metric in result["measurements"]}
        for label, _, _ in variants
    }
    differences = {metric: round(median(p["candidate"][metric] - p["before"][metric] for p in measured), 3)
                   for metric in result["measurements"]}
    return {"baseline": revision, "hardware": platform.machine(), "hashes": result["hashes"], "samples": samples,
            "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
            "medians": summaries, "pairedMedianDelta": differences}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--revision")
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--pairs", type=int)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-print-missing-pdf")
    args = parser.parse_args()
    if args.pairs is not None and (args.pairs < 1 or args.before or not args.revision):
        parser.error("Paired mode requires positive --pairs and --revision without --before")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="check-", dir=args.output.resolve()))
    print("Evidence", folder, flush=True)
    binary = args.probe or build(folder, args.revision if args.before else None)
    if args.pairs is not None:
        base = folder / "baseline"
        base.mkdir()
        baseline = args.baseline_probe or build(base, args.revision)
        result = paired(folder, baseline, binary, args.bridge, args.revision, args.pairs)
    else:
        result = sample(folder, binary, args.bridge, before=args.before)
    (folder / "native.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(result.get("medians", result), ensure_ascii=False))


if __name__ == "__main__":
    main()
