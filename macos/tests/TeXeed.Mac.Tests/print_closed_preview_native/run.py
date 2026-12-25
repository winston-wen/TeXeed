#!/usr/bin/env python3
"""Replay File > Print before and after closing the only preview in a hidden native workspace."""

import argparse
from base64 import b64decode
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import re
import shutil
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = REPO / "tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64"
FIXTURE_SHA256 = "52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f"


def equal_first_two_pages(fixture):
    """Keep the fixture page IDs distinct and give page one the same geometry and stream as page two."""
    objects = re.findall(rb"(?m)^(\d+) 0 obj\n(.*?)\nendobj\n", fixture, flags=re.DOTALL)
    assert [int(number) for number, _ in objects] == list(range(1, 12))
    objects[3] = (b"4", objects[5][1])
    rebuilt = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, body in objects:
        offsets.append(len(rebuilt))
        rebuilt.extend(number + b" 0 obj\n" + body + b"\nendobj\n")
    index = len(rebuilt)
    rebuilt.extend(b"xref\n0 12\n0000000000 65535 f \n")
    for offset in offsets:
        rebuilt.extend(f"{offset:010} 00000 n \n".encode("ascii"))
    rebuilt.extend(f"trailer\n<< /Size 12 /Root 1 0 R >>\nstartxref\n{index}\n%%EOF\n".encode("ascii"))
    return bytes(rebuilt)


def build(output, revision=None):
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCES)), cwd=REPO)
        subprocess.run(["tar", "-xf", "-", "-C", output], input=archive, check=True)
    else:
        shutil.copytree(REPO / SOURCES, output / SOURCES)
    sources = output / SOURCES
    delegate = sources / "AppDelegate.swift"
    code = delegate.read_text()
    start = code.index("@main struct TeXeedMain")
    end = code.index("@MainActor final class AppDelegate", start)
    code = code[:start] + code[end:]
    code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "")
    code = code.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "")
    delegate.write_text(code + """
extension AppDelegate {
    var printProbeState: Workspace { state }
    func printProbePreview(_ path: String) -> PDFPreview? { previewForEntry(path) }
    func printProbeWaitForPersistence() async { await persistenceTask?.value }
}
""")
    print_window = sources / "AdvancedPrintWindow.swift"
    code = print_window.read_text()
    start = code.index("        guard let window = printWindow.window else { return }\n")
    end = code.index("    static func open(url: URL", start)
    print_window.write_text(code[:start] + """        ClosedPreviewProbeCapture.controller = printWindow
    }

""" + code[end:] + """
extension AdvancedPrintWindow {
    var probeSource: PDFPrintSource { source }
    var probeCurrentPage: String { scope[PDFPrintScope.currentPage.rawValue].title }
    var probeRegionAvailable: Bool { scope[PDFPrintScope.visibleRegion.rawValue].isEnabled }
    var probeRasterReady: Bool { preview.image != nil }
    func probeWaitForRendering() async { await imageUpdate?.value }
}
""")
    binary = output / "probe"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j", "4",
                    *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=220)
    return binary


def sample(folder, binary, fixture, bridge, before, extended=False):
    project, home = folder / "project", folder / "home"
    project.mkdir()
    home.mkdir()
    fixture_tex = b"\\documentclass{article}\n\\begin{document}\nFirst page.\\newpage\nSecond page.\\newpage\nThird page.\n\\end{document}\n"
    source = project / "main.tex"
    pdf = project / "main.pdf"
    source.write_bytes(fixture_tex)
    pdf.write_bytes(fixture)
    key = sha256(source.name.encode()).hexdigest()[:16]
    isolated_pdf = project / ".texeed/preview" / ("entry-" + key) / source.with_suffix(".pdf").name
    isolated_pdf.parent.mkdir(parents=True)
    isolated_pdf.write_bytes(fixture)
    if extended:
        (project / "B.tex").write_bytes(fixture_tex)
        (project / "B.pdf").write_bytes(fixture)
    environment = dict(os.environ, TEXEED_HOME=str(folder / "core"), CFFIXED_USER_HOME=str(home),
                       TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    command = [binary.resolve(), source, isolated_pdf, *(["--before"] if before else []),
               *(["--extended"] if extended else [])]
    result = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=30)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    assert source.read_bytes() == fixture_tex and pdf.read_bytes() == fixture
    if not extended:
        assert isolated_pdf.read_bytes() == fixture
    return dict(json.loads(result.stdout), fixtureSHA256=sha256(fixture).hexdigest(), sourceSHA256=sha256(fixture_tex).hexdigest())


def paired(folder, baseline, candidate, fixture, bridge, revision, pairs):
    samples = []
    variants = (("before", baseline, True), ("candidate", candidate, False))
    for index in range(pairs + 2):
        for variant, program, before in (variants if index % 2 == 0 else reversed(variants)):
            directory = folder / f"{index + 1:02}-{variant}"
            directory.mkdir()
            trial = sample(directory, program, fixture, bridge, before)
            samples.append(dict(trial["measurements"], variant=variant, round=index + 1, warmup=index < 2))
    measured = [{row["variant"]: row for row in samples if row["round"] == index + 1} for index in range(2, pairs + 2)]
    return {"baseline": revision, "fixtureSHA256": trial["fixtureSHA256"], "sourceSHA256": trial["sourceSHA256"],
            "hardware": platform.machine(),
            "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(), "samples": samples,
            "medians": {variant: {key: round(median(pair[variant][key] for pair in measured), 3)
                                  for key in trial["measurements"]} for variant, *_ in variants},
            "pairedMedianDelta": {key: round(median(pair["candidate"][key] - pair["before"][key] for pair in measured), 3)
                                  for key in trial["measurements"]}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, help="Optional copy of the Windows mixed-size PDF")
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--revision")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--extended", action="store_true", help="Verify reopen, recompilation and an independent second entry")
    parser.add_argument("--pairs", type=int)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--equal-first-two", action="store_true", help="Repeat the performance comparison with equal first and second faces")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-print-closed-preview")
    args = parser.parse_args()
    fixture = args.fixture.read_bytes() if args.fixture else b64decode(FIXTURE.read_bytes())
    if sha256(fixture).hexdigest() != FIXTURE_SHA256:
        parser.error("The mixed-size three-page PDF must match the original Windows fixture bytes")
    if args.equal_first_two:
        if args.pairs is None:
            parser.error("The equal-page diagnostic requires --pairs")
        fixture = equal_first_two_pages(fixture)
    bridge = args.bridge.resolve(strict=True)
    if args.before and args.extended:
        parser.error("The extended replay checks the candidate")
    if args.pairs is not None and (args.pairs < 1 or not args.revision or args.before or args.extended):
        parser.error("Paired mode requires positive --pairs and --revision, without --before or --extended")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="check-", dir=args.output.resolve()))
    print("Evidence", folder, flush=True)
    binary = args.probe or build(folder, args.revision if args.before else None)
    if args.pairs is not None:
        baseline_folder = folder / "baseline"
        baseline_folder.mkdir()
        baseline = args.baseline_probe or build(baseline_folder, args.revision)
        result = paired(folder, baseline, binary, fixture, bridge, args.revision, args.pairs)
    else:
        result = sample(folder, binary, fixture, bridge, args.before, args.extended)
    (folder / "native.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(result.get("medians", result), ensure_ascii=False))


if __name__ == "__main__":
    main()
