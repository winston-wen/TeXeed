#!/usr/bin/env python3
"""Test Markdown directory, same-root Open and focused Save in a hidden AppKit workspace."""
import argparse
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
CELL_RAPID_PHASE = "undo-cell-rapid"
TAB_PHASES = ("undo-tab-order", "undo-tab-single", "undo-tab-save")
CELL_HISTORY_PHASES = ("undo-cell-history-document", "undo-cell-history-cell")
CELL_SELECTION_PHASES = ("undo-cell-selection-zero", "undo-cell-selection-above", "undo-cell-selection-below",
                         "undo-cell-selection-range", "undo-cell-selection-active", "undo-cell-selection-fast")


def build(source_root, directory, directory_test=False):
    sources = directory / "sources"
    shutil.copytree(source_root / SOURCES, sources)
    application = sources / "AppDelegate.swift"
    code = application.read_text()
    start = code.index("@main struct TeXeedMain")
    end = code.index("@MainActor final class AppDelegate")
    code = code[:start] + code[end:]
    launch = "        window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)\n"
    if launch not in code:
        raise RuntimeError("Cannot remove app launch presentation for this offscreen probe")
    application.write_text(code.replace(launch, "", 1))
    binary = directory / "probe"
    subprocess.run(["swiftc", "-O", "-j", "6", "-swift-version", "5", "-parse-as-library",
                    *(["-DDIRECTORY_WORKSPACE"] if directory_test else []), *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary],
                   check=True, timeout=180)
    return binary


def trial(binary, bridge, directory, phase, before=False):
    directory.mkdir(parents=True, exist_ok=True)
    project = directory / "project"
    (project / "assets").mkdir(parents=True)
    main = "# 主文稿\n\n正文 **原样**。\n"
    if phase in CELL_SELECTION_PHASES and phase != "undo-cell-selection-zero":
        main += "\n正文上方锚点\n\n" + "正文上方间距\n\n" * 36
        main += "| A |\n|---|\n| 原样 |\n\n"
        main += "正文下方间距\n\n" * 36 + "正文下方锚点\n"
    elif phase == CELL_RAPID_PHASE:
        main += "\n| A | B |\n|---|---|\n| 原样 | 保留 |\n"
    elif phase in ("undo-table", "undo-cell-selection-zero") or phase in TAB_PHASES or phase in CELL_HISTORY_PHASES:
        main += "\n| A |\n|---|\n| 原样 |\n"
    (project / "main.md").write_bytes(main.encode())
    (project / "sibling.md").write_bytes("# 同目录\n\n第二份 Markdown。\n".encode())
    (project / "assets/sample.txt").write_bytes(b"plain asset\n")
    home = directory / "home"
    home.mkdir()
    env = dict(os.environ, TEXEED_HOME=str(directory / "core"), CFFIXED_USER_HOME=str(home),
               TEXEED_MAC_BRIDGE=str(bridge), TEXEED_MARKDOWN_WORKSPACE_PROJECT=str(project),
               TEXEED_MARKDOWN_WORKSPACE_PHASE=phase)
    if phase == "race" or phase in TAB_PHASES or phase in ("undo-cell-selection-fast", CELL_RAPID_PHASE):
        gate = directory / "gate"
        gate.mkdir()
        script = "read_gate.py" if phase == "race" else "table_edit_gate.py"
        env.update(TEXEED_MAC_BRIDGE=str(HERE / script), TEXEED_MARKDOWN_REAL_BRIDGE=str(bridge),
                   TEXEED_MARKDOWN_WORKSPACE_GATE=str(gate))
    command = [binary, "--before"] if before else [binary]
    result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=35)
    (directory / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return json.loads(result.stdout)


def measure(candidate, baseline, bridge, directory, count, metrics):
    pairs = []
    for index in range(count):
        pair = {}
        builds = [("baseline", baseline), ("candidate", candidate)]
        if index % 2:
            builds.reverse()
        for label, binary in builds:
            pair[label] = {
                phase: trial(binary, bridge, directory / f"{index + 1}-{label}-{phase}", phase, label == "baseline")
                for phase in metrics
            }
        pairs.append(pair)
        print(f"Paired {', '.join(metrics)} {index + 1}/{count}", flush=True)
    medians = {}
    for phase, timing in metrics.items():
        readings = {phase: timing}
        if "cellWrites" in pairs[0]["baseline"][phase]:
            readings[f"{phase}/cellWrites"] = "cellWrites"
        for label, reading in readings.items():
            medians[label] = {}
            for key in pairs[0]["baseline"][phase][reading]:
                before = [pair["baseline"][phase][reading][key] for pair in pairs]
                after = [pair["candidate"][phase][reading][key] for pair in pairs]
                medians[label][key] = {
                    "baseline": statistics.median(before), "candidate": statistics.median(after),
                    "pairedDelta": statistics.median(b - a for a, b in zip(before, after)),
                }
    return {"medians": medians, "pairs": pairs}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--source-root", type=Path, default=REPO)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--paired-before", type=Path)
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--save-attribution", action="store_true")
    scenario.add_argument("--directory", action="store_true")
    scenario.add_argument("--source-undo", action="store_true")
    scenario.add_argument("--tab-order", action="store_true")
    scenario.add_argument("--cell-undo-groups", action="store_true")
    scenario.add_argument("--cell-undo-rapid", action="store_true")
    scenario.add_argument("--cell-undo-selection", action="store_true")
    scenario.add_argument("--cell-undo-selection-fast", action="store_true")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/markdown-project-workspace")
    args = parser.parse_args()
    if args.paired_before and (not args.binary or args.before or args.samples < 1):
        parser.error("--paired-before requires --binary, a positive --samples count and candidate mode")
    if args.save_attribution and (args.paired_before or args.samples < 1):
        parser.error("--save-attribution requires a positive --samples count and no paired binary")
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(directory, flush=True)
    binary = args.binary.resolve() if args.binary else build(args.source_root.resolve(), directory, args.directory)
    bridge = args.bridge.resolve()
    if args.paired_before:
        if args.tab_order:
            metrics = {"undo-tab-order": "navigation"}
        elif args.cell_undo_rapid:
            metrics = {CELL_RAPID_PHASE: "firstUndo"}
        elif args.cell_undo_groups:
            metrics = dict.fromkeys(CELL_HISTORY_PHASES, "firstUndo")
        elif args.cell_undo_selection:
            metrics = {"undo-cell-selection-range": "firstUndo", "undo-cell-selection-active": "firstUndo"}
        elif args.source_undo:
            metrics = {"undo-edit": "shortcut", "undo-tabs": "shortcut"}
        else:
            metrics = {"catalogue": "directory", "open": "open", "save": "save"}
        evidence = measure(binary, args.paired_before.resolve(), bridge, directory, args.samples, metrics)
        print(json.dumps(evidence["medians"], ensure_ascii=False, indent=2, sort_keys=True))
    elif args.save_attribution:
        evidence = {"saveAttribution": [
            trial(binary, bridge, directory / f"save-attribution-{index + 1}", "save-attribution", args.before)
            for index in range(args.samples)
        ]}
        print(json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True))
    else:
        if args.tab_order:
            phases = TAB_PHASES
        elif args.cell_undo_rapid:
            phases = (CELL_RAPID_PHASE,)
        elif args.cell_undo_groups:
            phases = CELL_HISTORY_PHASES
        elif args.cell_undo_selection:
            phases = CELL_SELECTION_PHASES
        elif args.cell_undo_selection_fast:
            phases = ("undo-cell-selection-fast",)
        elif args.directory:
            phases = ("directory",)
        elif args.source_undo:
            phases = ("undo-edit", "undo-tabs", "undo-table")
        else:
            phases = ("catalogue", "open", "save", "race") if args.before else ("catalogue", "open", "dirty-open", "save", "tree", "race")
        evidence = {phase: trial(binary, bridge, directory / phase, phase, args.before) for phase in phases}
        print(json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True))
    (directory / "evidence.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
