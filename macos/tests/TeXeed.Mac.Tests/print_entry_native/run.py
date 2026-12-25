#!/usr/bin/env python3
"""Replay advanced-print entry from the real TeXeed workspace."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def compile_probe(sources, destination, offscreen=False, owner_sheet=False):
    source_dir = destination.parent / (destination.name + "-source")
    source_dir.mkdir()
    for source in sources.glob("*.swift"):
        target = source_dir / source.name
        if source.name == "AppDelegate.swift":
            contents = source.read_text()
            start = contents.index("@main struct TeXeedMain")
            stop = contents.index("@MainActor final class AppDelegate")
            contents = contents[:start] + contents[stop:]
            if offscreen:
                contents = contents.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
                contents = contents.replace("        window.center()", "        window.setFrameOrigin(NSPoint(x: -3000, y: 60))", 1)
            target.write_text(contents)
        elif offscreen and source.name == "TeXeedWindow.swift":
            target.write_text(source.read_text().replace("class TeXeedWindow: NSWindow {", """class TeXeedWindow: NSWindow {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        alphaValue = 0
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }""", 1))
        elif offscreen and source.name == "AdvancedPrintWindow.swift":
            contents = source.read_text().replace("        realWindow.center()",
                "        realWindow.setFrameOrigin(NSPoint(x: -3000, y: 60))", 1)
            if owner_sheet:
                # Supply a destination without displaying the system save sheet.
                save_panel = "            let panel = NSSavePanel()"
                assert contents.count(save_panel) == 1
                contents = contents.replace(save_panel, """            if let destination = PrintExportProbe.destination {
                writeExport(to: destination, source: source, faces: output, settings: settings)
                return
            }
""" + save_panel)
            target.write_text(contents)
        else:
            shutil.copy2(source, target)
    optimization = ["-O", "-j", "6"] if offscreen else []
    layout = ["-D", "WORKSPACE_TAB_LAYOUT"] if (source_dir / "WorkspaceTabLayout.swift").is_file() else []
    document = (source_dir / "PDFPrintDocument.swift").read_text()
    artwork = ["-D", "TEXEED_VECTOR_PRINT_PROBE"] if "class PDFPrintArtwork:" in document else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *artwork, *optimization, *layout, *sorted(source_dir.glob("*.swift")),
                    HERE.parent / "PrintPreviewTestArtwork.swift", HERE / "Probe.swift", "-o", destination], check=True, timeout=180)


def run_trial(binary, root, fixture, bridge, flags):
    root.mkdir()
    project = root / "PrintableProject"
    project.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nPrinting from page two.\n\\end{document}\n")
    shutil.copy2(fixture, project / "main.pdf")
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(root / "core"), TEXEED_MAC_BRIDGE=str(bridge))
    result = subprocess.run([binary, "--probe", project, *flags], env=env, capture_output=True, text=True, timeout=90)
    (root / "run.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stdout + result.stderr, end="")
        result.check_returncode()
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    comparison = parser.add_mutually_exclusive_group()
    comparison.add_argument("--before-sources", type=Path)
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--second-fixture", type=Path, help="Replay the second two-page comparison PDF with --controls")
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-print-entry")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--controls", action="store_true", help="Replay modal settings, page field and custom scale interactions")
    parser.add_argument("--direct-choices", action="store_true", help="Exercise the native visible range, parity and layout controls")
    parser.add_argument("--source-paper-controls", action="store_true", help="Exercise PDF paper sizing across all layouts offscreen")
    parser.add_argument("--owner-sheet", action="store_true", help="Verify closing and reopening advanced print from a new reader page or crop")
    parser.add_argument("--print-menu", action="store_true", help="Verify one visible print command and both native equivalents offscreen")
    parser.add_argument("--paper-hit", action="store_true", help="Verify clicks on paper and preview margins before and after zoom")
    parser.add_argument("--scale-choices", action="store_true", help="Verify visible single-page scale choices and their rendered output")
    parser.add_argument("--reuse-probes", type=Path, help="Use the already compiled before and candidate probe executables")
    comparison.add_argument("--compare-settings", metavar="REVISION", help="Interleave the Page Setup benchmark with a current-UI source revision")
    comparison.add_argument("--compare-choices", metavar="REVISION", help="Interleave direct choices with the prior popup controls")
    comparison.add_argument("--compare-source-paper", metavar="REVISION", help="Interleave the source-paper controls with an earlier release")
    comparison.add_argument("--compare-owner-sheet", metavar="REVISION", help="Interleave the repeated open workflow with the nonmodal release")
    comparison.add_argument("--compare-print-menu", metavar="REVISION", help="Interleave native print entry before and after hiding its alias")
    comparison.add_argument("--compare-paper-hit", metavar="REVISION", help="Interleave native double-clicks on the print paper and side margin")
    comparison.add_argument("--compare-scale-choices", metavar="REVISION", help="Compare direct scale choices with the previous popup")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="entry-"))
    print(f"Evidence: {run}", flush=True)
    binaries = []
    direct = args.direct_choices or bool(args.compare_choices)
    source_paper = args.source_paper_controls or bool(args.compare_source_paper)
    owner_sheet = args.owner_sheet or bool(args.compare_owner_sheet)
    print_menu = args.print_menu or bool(args.compare_print_menu)
    paper_hit = args.paper_hit or bool(args.compare_paper_hit)
    scale_choices = args.scale_choices or bool(args.compare_scale_choices)
    paper_flags = ["--paper-hit"] + ([] if args.paper_hit else ["--measure-paper-hit"])
    offscreen = direct or source_paper or owner_sheet or print_menu or paper_hit or scale_choices
    revision = (args.compare_choices or args.compare_settings or args.compare_source_paper or args.compare_owner_sheet
                or args.compare_print_menu or args.compare_paper_hit or args.compare_scale_choices)
    probes = args.reuse_probes.resolve() if args.reuse_probes else run
    if revision:
        before = probes / "before"
        if not args.reuse_probes:
            source_snapshot = run / "baseline-source"
            source_snapshot.mkdir()
            source_path = "src/TeXeed.Mac/Sources/TeXeedMac"
            archive = subprocess.check_output(mac_history.archive(revision, source_path), cwd=REPO)
            subprocess.run(["tar", "-x", "-C", source_snapshot], input=archive, check=True)
            compile_probe(source_snapshot / source_path, before, offscreen=offscreen, owner_sheet=owner_sheet)
        if args.compare_paper_hit:
            benchmarks = paper_flags + ["--before-paper-hit"]
        elif args.compare_scale_choices:
            benchmarks = ["--scale-choices", "--before-scale-choices", "--measure-scale-choices"]
        elif args.compare_print_menu:
            benchmarks = ["--print-menu", "--before-print-menu"]
        elif args.compare_owner_sheet:
            benchmarks = ["--owner-sheet", "--before-owner-sheet"]
        elif args.compare_source_paper:
            benchmarks = ["--source-paper-controls", "--before-source-paper"]
        elif args.compare_choices:
            benchmarks = ["--direct-choices", "--before-direct"]
        else:
            benchmarks = ["--measure-settings"]
        binaries.append((before, benchmarks))
    elif args.before_sources:
        before = probes / "before"
        if not args.reuse_probes:
            compile_probe(args.before_sources, before)
        binaries.append((before, ["--baseline"]))
    candidate = probes / "candidate"
    if not args.reuse_probes:
        compile_probe(args.sources, candidate, offscreen=offscreen, owner_sheet=owner_sheet)
    flags = ["--controls"] if args.controls else []
    if args.second_fixture:
        flags.extend(["--second-fixture", str(args.second_fixture.resolve())])
    if args.compare_settings:
        flags.append("--measure-settings")
    if direct:
        flags.append("--direct-choices")
    if source_paper:
        flags.append("--source-paper-controls")
    if owner_sheet:
        flags.append("--owner-sheet")
    if print_menu:
        flags.append("--print-menu")
    if paper_hit:
        flags.extend(paper_flags)
    if scale_choices:
        flags.append("--scale-choices")
    if args.compare_scale_choices:
        flags.append("--measure-scale-choices")
    if offscreen:
        binaries = [(binary, flags + ["--offscreen"]) for binary, flags in binaries]
        flags.append("--offscreen")
    binaries.append((candidate, flags))

    observations = {
        "beforeRevision": revision or "3daf8d1",
        "fixtureSHA256": hashlib.sha256(args.fixture.read_bytes()).hexdigest(),
        "bridgeSHA256": hashlib.sha256(args.bridge.read_bytes()).hexdigest(),
        "scenario": "Same mixed size PDF as Windows, reader page 2 zoom 180%. "
                    "Real File menu action and native AppKit key equivalents. "
                    "Measure through first raster. Net live native malloc delta and visible NSControls.",
        "before": [], "candidate": [],
    }
    if args.compare_settings:
        observations["scenario"] += " Open and lay out Page Setup, then cancel without printing."
        observations["warmupPairs"] = 1
    if args.compare_choices:
        observations["scenario"] += " Offscreen optimized AppKit. Match all visible range, parity and layout choices to their prior popup actions."
    if args.compare_source_paper:
        observations["scenario"] += " Offscreen optimized AppKit. Use PDF page size, change all print layouts, and return to Single."
    if owner_sheet:
        observations["scenario"] = ("Transparent offscreen AppKit windows. Open from page 1, close, open from page 3, "
                                    "change the reader crop, reopen and export. Compare settled preview rasters, "
                                    "net live native malloc and visible native controls.")
    if print_menu:
        observations["scenario"] += (" Measure native File menu layout, actual visible rows and both Quartz key equivalents "
                                     "using the same three-page PDF. Confirm unavailable routes while no PDF is open.")
    if paper_hit:
        observations["scenario"] = ("Offscreen AppKit, normal Command-P on the three-page PDF. "
                                    "Measure a double-click inside the paper and then one outside after mouse dispatch "
                                    "and a 50 ms layout allowance. Retain rendered output face and preview focus.")
    if scale_choices:
        actions = ("Dispatch the native action for each scale without synthetic control highlighting. "
                   if args.compare_scale_choices else "Click each visible scale choice on the same print face. ")
        observations["scenario"] = ("Offscreen optimized AppKit. Command-P on the Windows three-page PDF. " + actions +
                                    "Measure through the replacement raster and deferred layout. No printer submission.")
    if (args.compare_choices or args.compare_source_paper or args.compare_owner_sheet or args.compare_print_menu
            or (args.compare_paper_hit and not args.paper_hit) or args.compare_scale_choices):
        observations["warmupPairs"] = 1
        for binary, flags in binaries:
            run_trial(binary, run / f"{binary.name}-warmup", args.fixture, args.bridge.resolve(), flags)
    if args.second_fixture:
        observations["secondFixtureSHA256"] = hashlib.sha256(args.second_fixture.read_bytes()).hexdigest()
    for index in range(args.samples):
        for binary, flags in (binaries if index % 2 == 0 else reversed(binaries)):
            sample = run_trial(binary, run / f"{binary.name}-{index + 1}", args.fixture, args.bridge.resolve(), flags)
            observations[binary.name].append(sample)
    (run / "native.json").write_text(json.dumps(observations, indent=2, ensure_ascii=False) + "\n")
    if args.paper_hit:
        print("PASS print paper and margin double-click, zoom, scroll and output face")
    elif paper_hit:
        print("PASS paired paper and margin double-clicks")
    elif owner_sheet:
        print("PASS print ownership, reopen with a new page, viewport and PDF, nested detail sheet and cropped export")
    elif scale_choices:
        print("PASS advanced-print choices, preserved custom scale and native output")
    else:
        print("PASS real File → Print and preview, Command+P, Command+Shift+P, detail view and live PDF viewport")


if __name__ == "__main__":
    main()
