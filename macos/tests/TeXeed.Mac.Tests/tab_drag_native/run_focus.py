#!/usr/bin/env python3
"""Verify which workspace tab a real AppKit Command-W closes after docking a PDF."""
import argparse
import json
import os
from pathlib import Path
import sys
import shutil
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(out, revision, tab_grip=False, tab_image=False):
    out.mkdir()
    binary = out / "TeXeedDockFocusProbe"
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SWIFT)), cwd=REPO)
        subprocess.run(["tar", "-x", "-C", out], input=archive, check=True)
        path = out / SWIFT
    else:
        path = out / "source"
        shutil.copytree(REPO / SWIFT, path)
    delegate = path / "AppDelegate.swift"
    code = delegate.read_text()
    start = code.index("@main struct TeXeedMain")
    end = code.index("@MainActor final class AppDelegate")
    code = (code[:start] + code[end:]).replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    delegate.write_text(code)
    popup = path / "AIAnswerAnnotationPopup.swift"
    if popup.exists():
        popup.write_text(popup.read_text().replace("        panel.orderFront(nil)",
            "        panel.alphaValue = owner.alphaValue\n        panel.orderFront(nil)", 1))
    if tab_grip:
        docks = path / "AdditionalPDFDocks.swift"
        code = docks.read_text()
        launch = "beginDraggingSession(with: [item], event: next, source: self)"
        assert code.count(launch) == 1
        docks.write_text(code.replace(launch, "TabGripCapture.begin(self, item: item, event: next)"))
    fixture_flags = ("-D", "NATIVE_TAB_IMAGE_FIXTURE") if tab_image else ()
    if "var outerDock:" in (path / "AdditionalPDFDocks.swift").read_text():
        fixture_flags += ("-DOUTER_DOCKS",)
    if "var dragModifiers:" in (path / "AdditionalPDFDocks.swift").read_text():
        fixture_flags += ("-DLOCAL_SPLITS",)
    subprocess.run(["xcrun", "swiftc", "-O", "-j6", "-swift-version", "5", "-parse-as-library", *fixture_flags,
                    *sorted(path.glob("*.swift")), HERE / "DockDrag.swift", HERE / "FocusProbe.swift",
                    HERE / "DockEdgeProbe.swift", HERE / "DockLayoutProbe.swift", HERE / "MiddleClickProbe.swift", HERE / "TabGripProbe.swift", HERE / "TabContextFocusProbe.swift",
                    "-o", binary],
                   check=True)
    return binary


def fixture(folder):
    folder.mkdir(parents=True)
    root = folder / "fixture"
    root.mkdir()
    for letter, count in (("alpha", 1), ("beta", 2)):
        pages = "\\newpage\n".join(f"PDF article-{letter} page {page}. Some visible printed text.\n"
                                   for page in range(1, count + 1))
        (root / f"article-{letter}.tex").write_text("\\documentclass{article}\n\\begin{document}\n" +
                                                 pages + "\\end{document}\n")
    return root / "article-alpha.tex"


def probe(binary, source, bridge, flag="", logfile="run.log"):
    folder = source.parent.parent
    home = folder / "home"
    home.mkdir(exist_ok=True)
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    result = subprocess.run([binary, "--probe", source, *(flag.split() if isinstance(flag, str) else flag)], env=env, timeout=55,
                            capture_output=True, text=True)
    log = result.stdout + result.stderr
    (folder / logfile).write_text(log)
    print(log, end="", flush=True)
    result.check_returncode()


def compare(rows):
    metrics = ("dropMs", "settledMs", "heapChange", "controls", "closeMs", "closeHeapChange", "controlsAfterClose")
    return {metric: {version: statistics.median(row[version][metric] for row in rows)
                     for version in rows[0]} for metric in metrics}


def single_tab(out, previous, candidate, bridge, rounds):
    variants = [(name, binary, flag) for name, binary, flag in
                (("previous", previous, "--previous-"), ("candidate", candidate, "--")) if binary]
    if not variants:
        raise ValueError("No compiled probe for the single-tab test")
    all_modes = {}
    for mode in ("sole-base", "sole-dock"):
        pairs = []
        for index in range(rounds + 1):
            data = {}
            for name, binary, flag in (variants if index % 2 else reversed(variants)):
                source = fixture(out / f"{mode}-{index:02}-{name}")
                probe(binary, source, bridge, flag + mode)
                data[name] = json.loads((source.parent / "edge.json").read_text())
            if index or not rounds:
                pairs.append(data)
        metrics = ("hoverMs", "dropMs", "dropSettledMs", "postDropHeapChange", "controlsBefore", "controlsAfter",
                   "twoTabDropMs", "twoTabSettledMs", "twoTabHeapChange", "twoTabControls")
        medians = {metric: {name: statistics.median(pair[name][metric] for pair in pairs)
                            for name in pairs[0]} for metric in metrics}
        all_modes[mode] = {"pairs": pairs, "medians": medians}
    (out / "single-tab.json").write_text(json.dumps(all_modes, indent=2) + "\n")
    print(json.dumps({mode: result["medians"] for mode, result in all_modes.items()}, indent=2), flush=True)


def dock_layout(out, previous, candidate, bridge, rounds, quick, selected_mode):
    variants = [("previous", previous, ["--previous"]), ("candidate", candidate, [])]
    variants = [case for case in variants if case[1]]
    if rounds:
        all_modes = {}
        for name in ((selected_mode,) if selected_mode else ("bottom", "mixed")):
            report = "save-from-pdf.json" if name == "save-pdf" else "dock-layout.json"
            pairs = []
            for index in range(rounds + 1):
                values = {}
                for version, binary, flags in (variants if index % 2 else reversed(variants)):
                    source = fixture(out / f"{name}-{index:02}-{version}")
                    probe(binary, source, bridge, [f"--layout-{name}", *flags])
                    values[version] = json.loads((source.parent / report).read_text())
                if index:
                    pairs.append(values)
            measures = ("closeMs", "closeSettledMs", "closeHeap", "controlsPDFOnly",
                        "reopenMs", "reopenSettledMs", "reopenHeap", "controlsWithSource")
            if name == "save-pdf":
                measures = ("commandMs", "netLiveHeap", "visibleControls")
            medians = {metric: {version: statistics.median(pair[version][metric] for pair in pairs)
                                for version in pairs[0]} for metric in measures}
            all_modes[name] = {"pairs": pairs, "medians": medians}
        (out / "dock-layout.json").write_text(json.dumps(all_modes, indent=2) + "\n")
        print(json.dumps({mode: data["medians"] for mode, data in all_modes.items()}, indent=2), flush=True)
        return
    for version, binary, flags in variants:
        if selected_mode:
            modes = (selected_mode,)
        elif quick or version == "previous":
            modes = ("bottom", "mixed", "save-pdf")
        else:
            modes = ("bottom", "top", "left", "right", "mixed", "native-mixed", "grouped", "marking", "inverse", "save-pdf")
        for name in modes:
            probe(binary, fixture(out / f"{version}-{name}"), bridge, [f"--layout-{name}", *flags])
        if selected_mode:
            continue
        reopened = fixture(out / f"{version}-cold")
        probe(binary, reopened, bridge, ["--layout-save", *flags], "seed.log")
        probe(binary, reopened, bridge, ["--layout-cold", *flags], "cold.log")


def middle_close(out, previous, candidate, bridge, rounds):
    variants = [(name, binary, options) for name, binary, options in
                (("previous", previous, ["--previous"]), ("candidate", candidate, [])) if binary]
    samples = []
    for index in range(rounds + 1):
        data = {}
        for name, binary, options in (variants if index % 2 else reversed(variants)):
            source = fixture(out / f"{index:02}-{name}")
            probe(binary, source, bridge, ["--middle-close", *options])
            data[name] = json.loads((source.parent / "middle-close.json").read_text())
            if not rounds:
                cross = fixture(out / f"{index:02}-{name}-focus")
                probe(binary, cross, bridge, ["--middle-focus", *options])
        if index or not rounds:
            samples.append(data)
    metrics = ("middleMs", "middleSettledMs", "middleHeapChange", "middleControls",
               "ordinaryMs", "ordinarySettledMs", "ordinaryHeapChange", "ordinaryControls", "canceledMs")
    medians = {metric: {version: statistics.median(sample[version][metric] for sample in samples)
                        for version in samples[0]} for metric in metrics}
    (out / "middle-close.json").write_text(json.dumps({"pairs": samples, "medians": medians}, indent=2) + "\n")
    print(json.dumps(medians, indent=2), flush=True)



def tab_pointer(out, previous, candidate, bridge, rounds, case, previous_context_keeps_grid, require_native_escape, tab_image=False):
    previous_flags = ["--expect-tab-bitmap"] if tab_image else ["--previous"]
    if previous_context_keeps_grid:
        previous_flags.append("--context-keeps-grid")
    variants = [(name, binary, flags) for name, binary, flags in
                (("before", previous, previous_flags), ("candidate", candidate, ["--expect-no-tab-image"] if tab_image else [])) if binary]
    pairs = []
    for index in range(rounds + 1):
        pair = {}
        for label, binary, flags in (variants if index % 2 else reversed(variants)):
            source = fixture(out / f"{index:02}-{label}")
            options = ["--" + case, *flags]
            if require_native_escape:
                options.append("--require-native-menu-escape")
            probe(binary, source, bridge, options)
            pair[label] = json.loads((source.parent / (case + ".json")).read_text())
        pairs.append(pair)
    report = {"warmupPairs": int(bool(rounds)), "pairs": pairs}
    (out / (case + ".json")).write_text(json.dumps(report, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/native-dock-focus")
    parser.add_argument("--previous", help="Build and test an exact prior revision")
    parser.add_argument("--rounds", type=int, default=0)
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--previous-probe", type=Path)
    parser.add_argument("--compile-only", action="store_true", help="Build probes without running them")
    parser.add_argument("--basic", action="store_true")
    parser.add_argument("--dock-layout", action="store_true", help="Check workspace geometry with only extra PDF panes")
    parser.add_argument("--layout-quick", action="store_true")
    parser.add_argument("--layout-case", choices=("bottom", "mixed", "save-pdf"),
                        help="Run one geometry or PDF-only save case")
    parser.add_argument("--middle-close", action="store_true", help="Check tab middle-click closure and drag-out")
    parser.add_argument("--single-tab", action="store_true", help="Check edge drop with a single base or docked PDF tab")
    parser.add_argument("--tab-grip", action="store_true", help="Check tab drag initiation from title and padding")
    parser.add_argument("--tab-image", action="store_true", help="Compare the same tab drag, bitmap vs no drag image")
    parser.add_argument("--tab-context-focus", action="store_true", help="Check the grid focused by a native tab context menu")
    parser.add_argument("--previous-context-keeps-grid", action="store_true", help="The previous tab context retains the clicked grid after opening the menu")
    parser.add_argument("--require-native-menu-escape", action="store_true", help="Fail if a process-targeted Escape does not close native menu tracking")
    parser.add_argument("--only-baseline", action="store_true")
    parser.add_argument("--previous-closes-pdf", action="store_true",
                        help="Use PDF as the expected close target in both versions of an ordinary dock creation run")
    parser.add_argument("--same-target", action="store_true",
                        help="Compare both versions' dock close button and the candidate's Command-W on the same PDF")
    args = parser.parse_args()
    if args.only_baseline and not ((args.single_tab or args.tab_grip or args.tab_context_focus or args.tab_image) and (args.previous or args.previous_probe)):
        parser.error("--only-baseline needs a previous version and a tab test mode")
    bridge = args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    if not bridge.is_file():
        parser.error(f"Compiled Mac bridge is missing at {bridge}")
    if args.rounds and not (args.previous or args.previous_probe):
        parser.error("Paired timing needs an exact previous revision or an already built previous probe")
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print(out, flush=True)
    candidate = None if args.only_baseline else (args.candidate_probe or build(out / "new-binary", None, args.tab_grip or args.tab_image, args.tab_image))
    previous = args.previous_probe or (build(out / "old-binary", args.previous, args.tab_grip or args.tab_image, args.tab_image) if args.previous else None)
    if args.compile_only:
        return
    if args.tab_grip or args.tab_context_focus or args.tab_image:
        case = "tab-context-focus" if args.tab_context_focus else "tab-grip"
        tab_pointer(out, previous, candidate, bridge, args.rounds, case, args.previous_context_keeps_grid,
                    args.require_native_menu_escape, tab_image=args.tab_image)
        return
    if args.dock_layout:
        dock_layout(out, previous, candidate, bridge, args.rounds, args.layout_quick, args.layout_case)
        return
    if args.middle_close:
        middle_close(out, previous, candidate, bridge, args.rounds)
        return
    if args.single_tab:
        single_tab(out, previous, candidate, bridge, args.rounds)
        return
    if args.rounds:
        rows = []
        for index in range(args.rounds + 1):
            if args.same_target:
                cases = [("previousButton", previous, "--close-button"), ("candidateButton", candidate, "--close-button"),
                         ("candidateKey", candidate, "")]
                offset = index % len(cases)
                cases = cases[offset:] + cases[:offset]
            else:
                previous_flag = "" if args.previous_closes_pdf else "--previous"
                cases = [("previous", previous, previous_flag), ("candidate", candidate, "")]
                if index % 2 == 0:
                    cases.reverse()
            timings = {}
            for name, binary, flag in cases:
                source = fixture(out / f"{index:02}-{name}")
                probe(binary, source, bridge, flag)
                timings[name] = json.loads((source.parent / "focus.json").read_text())
            if index:
                rows.append(timings)
        (out / "comparison.json").write_text(json.dumps({"pairs": rows, "medians": compare(rows)}, indent=2))
        print(json.dumps(compare(rows), indent=2), flush=True)
        return
    if previous:
        probe(previous, fixture(out / "previous"), bridge, "" if args.previous_closes_pdf else "--previous")
    probe(candidate, fixture(out / "new"), bridge)
    if not args.basic:
        probe(candidate, fixture(out / "flows"), bridge, "--flows")
        reopened = fixture(out / "reopen")
        probe(candidate, reopened, bridge, "--persist", "persist.log")
        probe(candidate, reopened, bridge, "--reopen", "reopen.log")


if __name__ == "__main__":
    main()
