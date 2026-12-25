#!/usr/bin/env python3
"""Replay workspace menu commands in a hidden AppKit window with an isolated TeX project."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
from statistics import median
import subprocess
import tempfile
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = REPO / "tests/performance-fixtures/workspace-entry-routing"
FILES = {path: (FIXTURE / path).read_bytes() for path in ("A.tex", "B.tex")}
EXPECTED_SOURCE = FIXTURE / "B-expected-live.tex"


def output(*args):
    return subprocess.check_output(args, cwd=REPO, text=True, timeout=30).strip()


def replace(source, old, new):
    if source.count(old) != 1:
        raise RuntimeError(f"Expected one probe anchor: {old}")
    return source.replace(old, new, 1)


def build(run, name, revision=None):
    destination = run / name
    destination.mkdir()
    if revision:
        paths = output(*mac_history.list_files(revision, str(SOURCES))).splitlines()
        files = {Path(path).name: output("git", "show", mac_history.source(f"{revision}:{path}")) + "\n"
                 for path in paths if path.endswith(".swift")}
    else:
        files = {path.name: path.read_text() for path in (REPO / SOURCES).glob("*.swift")}
    delegate = files["AppDelegate.swift"]
    first = delegate.index("@main struct TeXeedMain")
    last = delegate.index("@MainActor final class AppDelegate", first)
    delegate = delegate[:first] + delegate[last:]
    delegate = replace(delegate, "        NSApp.activate(ignoringOtherApps: true)\n", "")
    delegate = replace(delegate, "        window.makeKeyAndOrderFront(nil)\n", "")
    delegate = replace(delegate, '        window.setFrameAutosaveName("TeXeed Main")\n', "")
    delegate = replace(delegate, "private let defaults = UserDefaults.standard",
                       'private let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TEXEED_MENU_DEFAULTS"]!)!')
    delegate = replace(delegate, "        state.onError = { [weak self] in self?.present($0) }",
                       '        state.onError = { fputs("Bridge error: \\($0)\\n", stderr) }')
    # Capture the production export target after its guard, before presenting a save panel.
    by_entry = "private func exportPDF(" in delegate
    first = delegate.index('        let panel = NSSavePanel()', delegate.index('    @objc private func exportPDF(' if by_entry else '    @objc private func export()'))
    last = delegate.index('    @objc private func printPDF()', first)
    name_line = next(line for line in delegate[first:last].splitlines() if "panel.nameFieldStringValue = " in line)
    capture = '''        PreviewProbeCapture.exportURL = URL(fileURLWithPath: path)
    }

'''
    if by_entry:
        capture = capture.replace("URL(fileURLWithPath: path)", "target.url")
    delegate = delegate[:first] + name_line.replace("panel.nameFieldStringValue", "PreviewProbeCapture.exportName") + "\n" + capture + delegate[last:]
    pending_preview = "pendingPreviewActivation" if "PendingPreviewActivation" in delegate else "pendingWheelActivation"
    delegate += """
extension AppDelegate {
    var probeEntry: String? { state.mainPath }
    var probePDF: URL? { state.entry?.pdfPath.map { URL(fileURLWithPath: $0) } }
    var probeIdle: Bool { !state.opening && !state.building }
    var probeStatus: String { state.status }
    var probeQueuedPreview: String? { __PENDING_PREVIEW__?.entry }
    func probeSetDebounce(_ milliseconds: Int) { state.debounceMs = milliseconds }
    func probeSettleDeferredWork() async {
        await state.probeWaitForIndex()
        await persistenceTask?.value
    }
}
""".replace("__PENDING_PREVIEW__", pending_preview)
    files["AppDelegate.swift"] = delegate
    files["Workspace.swift"] = replace(files["Workspace.swift"],
                                       "                let (result, _) = try await compileSavedProject(current)",
                                       "                await PreviewProbeCapture.waitIfHoldingCompile()\n"
                                       "                let (result, _) = try await compileSavedProject(current)")
    files["Workspace.swift"] += "\nextension Workspace { func probeWaitForIndex() async { await indexTask?.value } }\n"
    pdf = files["PDFPreview.swift"]
    menu = next(call for call in ("makeContextMenu(source: press.location)",
                                  "makeContextMenu(at: point, source: press.location)",
                                  "contextMenu(at: point)") if call + ".popUp(" in pdf)
    pdf = replace(pdf, menu + ".popUp(positioning: nil, at: viewer.convert(point, from: nil), in: viewer)",
                  f"PreviewProbeCapture.capture(menu: {menu}, at: point)")
    files["PDFPreview.swift"] = pdf + """
extension PDFPreview {
    var probeMarking: Bool { marking }
    func probeWheelHit(_ point: NSPoint) -> Bool { eventHitsViewer(at: point) }
    var probeWheelRegion: CGRect? { annotationOverlay.selectedRegion }
    func probeSeedWheelRegion(at point: NSPoint) -> CGRect? {
        guard annotationOverlay.startSelection(at: point) else { return nil }
        annotationOverlay.finishSelection(at: NSPoint(x: point.x + 36, y: point.y + 24))
        return annotationOverlay.selectedRegion
    }
}
"""
    printing = files["AdvancedPrintWindow.swift"]
    signature = "    static func open(source: PDFPrintSource, owner: NSWindow?) {\n"
    first = printing.index(signature) + len(signature)
    last = printing.index("    static func open(url: URL", first)
    files["AdvancedPrintWindow.swift"] = printing[:first] + "        PreviewProbeCapture.printSource = source\n    }\n\n" + printing[last:]
    files["Probe.swift"] = (HERE / "Probe.swift").read_text()
    for filename, source in files.items():
        (destination / filename).write_text(source)
    binary = destination / "probe"
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-j", "6", "-parse-as-library",
                    *sorted(destination.glob("*.swift")), "-o", binary], check=True, timeout=250)
    return binary


def execute(binary, profiles, bridge, trial, *flags, project_name=None):
    profile = profiles / trial
    project = profile / "fixture"
    project.mkdir(parents=True)
    for path, source in FILES.items():
        (project / path).write_bytes(source)
    if project_name is not None:
        (project / ".texeed").mkdir()
        (project / ".texeed/project.json").write_text(json.dumps({"Name": project_name}))
    home = profile / "home"
    home.mkdir()
    suite = f"TeXeed.PreviewCommandProbe.{uuid.uuid4().hex}"
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(profile / "core"),
               TEXEED_MAC_BRIDGE=str(bridge), TEXEED_MENU_FIXTURE=str(project), TEXEED_MENU_DEFAULTS=suite,
               TEXEED_MENU_EXPECTED_B=str(EXPECTED_SOURCE))
    if project_name is not None:
        env["TEXEED_MENU_PROJECT_NAME"] = project_name
    try:
        result = subprocess.run([binary, *flags], env=env, capture_output=True, text=True, timeout=50)
        (profile / "probe.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            print(result.stderr, end="", flush=True)
            result.check_returncode()
        return json.loads(result.stdout)
    finally:
        subprocess.run(["defaults", "delete", suite], capture_output=True, timeout=12)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--before", help="Baseline revision to build for paired measurement")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-preview-command-targets")
    parser.add_argument("--legacy-live", action="store_true", help="Baseline predates live preview catch-up")
    parser.add_argument("--pairs", type=int, default=7)
    input_scope = parser.add_mutually_exclusive_group()
    input_scope.add_argument("--wheel-only", action="store_true", help="Check only preview switching on trackpad-like PDF scroll events")
    input_scope.add_argument("--inverse-only", action="store_true", help="Check PDF-to-source navigation from an inactive preview")
    input_scope.add_argument("--busy-inverse", action="store_true", help="Check PDF-to-source and context inputs during a gated build")
    input_scope.add_argument("--busy-context-selection", action="store_true", help="Check rectangle dismissal on press before a queued menu can open")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("Number of pairs must be positive")
    runtime = args.app.resolve() / "Contents/Resources/Runtime"
    if not (runtime / "TeXeed.Mac.Bridge").is_file():
        parser.error(f"No native bridge in {runtime}")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    subprocess.run(["cp", "-cR", runtime, run / "Runtime"], check=True, timeout=30)
    bridge = run / "Runtime/TeXeed.Mac.Bridge"
    with ThreadPoolExecutor(max_workers=2) as pool:
        candidate = pool.submit(build, run, "candidate")
        before = pool.submit(build, run, "before", args.before) if args.before else None
        selected = candidate.result()
        baseline = before.result() if before else None
    scope = []
    finished = "PDF context and output, main entry preview, and live compile after reenabling"
    if args.wheel_only:
        scope = ["--wheel-only"]
        finished = "PDF scroll targets, clip view position, annotation mode, momentum and zoom"
    elif args.inverse_only:
        scope = ["--inverse-only"]
        finished = "PDF inverse SyncTeX, source line and print target"
    elif args.busy_inverse:
        scope = ["--busy-inverse"]
        finished = "gated build, queued PDF input, latest selection, and print target"
    elif args.busy_context_selection:
        scope = ["--busy-context-selection"]
        finished = "PDF rectangle response to an inside and outside press before queued menu cancellation"
    functional = execute(selected, run, bridge, "functional", *scope)
    if not scope:
        functional = {"defaultProjectName": functional,
                      "configuredProjectName": execute(selected, run, bridge, "configured-name", project_name="Named project.pdf")}
    (run / "functional.json").write_text(json.dumps(functional, ensure_ascii=False, indent=2) + "\n")
    print(f"PASS {finished}", flush=True)
    if baseline is None:
        return
    baseline_flags = ["--baseline"] + (["--legacy-live"] if args.legacy_live else [])
    baseline_functional = execute(baseline, run, bridge, "baseline-functional", *baseline_flags, *scope)
    (run / "baseline-functional.json").write_text(json.dumps(baseline_functional, ensure_ascii=False, indent=2) + "\n")
    binaries = {"before": baseline, "candidate": selected}
    pairs = []
    for number in range(args.pairs + 1):
        pair = {}
        for name in (binaries if number % 2 == 0 else reversed(binaries)):
            flags = baseline_flags if name == "before" else []
            pair[name] = execute(binaries[name], run, bridge, f"{number}-{name}", "--measure", *flags, *scope)
        if number:
            pairs.append(pair)
        print(f"Paired run {number}/{args.pairs}", flush=True)
    measurements = ("elapsedMS", "settledMS", "liveBytesChanged", "visibleControls")
    if args.wheel_only or args.busy_context_selection:
        measurements = ("dispatchMS", *measurements)
    differences = {
        stage: {metric: median(pair["candidate"][stage][metric] - pair["before"][stage][metric] for pair in pairs)
                for metric in measurements}
        for stage in pairs[0]["before"]
    }
    evidence = {
        "beforeCommit": output("git", "rev-parse", args.before),
        "environment": {"macOS": platform.mac_ver()[0], "macOSBuild": output("sw_vers", "-buildVersion"),
                        "architecture": platform.machine(), "cpu": output("sysctl", "-n", "machdep.cpu.brand_string"),
                        "swift": next(line for line in output("swiftc", "--version").splitlines() if "Apple Swift version" in line)},
        "fixtureSha256": {path: sha256(data).hexdigest() for path, data in
                          {**FILES, EXPECTED_SOURCE.name: EXPECTED_SOURCE.read_bytes()}.items()},
        "conditions": {"application": "Never-ordered AppKit window in a prohibited-activation process, optimized Swift and fixture-only TeX",
                       "output": "Real PDF event routing and menu actions; capture the menu, export URL and PDF print source before showing native dialogs",
                       "live": "Old baseline waits for debounce only" if args.legacy_live else "Both wait for the actual write and rendered PDF after debounce",
                       "settledMS": "Through the pending index update and workspace reading-position persistence",
                       "visibleControls": "NSControl frames intersecting the workspace content root, excluding hidden ancestors",
                       "liveBytesChanged": "Difference in current malloc-zone bytes, including AppKit caches"},
        "pairs": pairs,
        "pairedMedianChange": differences,
    }
    if args.wheel_only:
        evidence["conditions"]["output"] = ("Generated phased pixel scroll events stay in-process. "
                                           "PDFPreview handles routing and AppKit's original clip view performs scrolling. "
                                           "Capture the production print source before showing the panel.")
        del evidence["conditions"]["live"]
    if args.inverse_only:
        evidence["conditions"]["output"] = ("Command-click and the inverse menu command use the same actual B.pdf text point. "
                                           "Both resolve through the real SyncTeX bridge. Capture the subsequent print source before showing the panel.")
        del evidence["conditions"]["live"]
    if args.busy_inverse:
        evidence["conditions"]["output"] = ("A real A build waits at a controlled pre-compiler gate. Native PDF events target B.pdf's second page. "
                                               "The ordinary AppKit menu is captured at its presentation boundary and its real action invokes SyncTeX.")
        evidence["conditions"]["settledMS"] = "Through release, actual compilation, resolving the clicked source, and deferred workspace work"
        del evidence["conditions"]["live"]
    if args.busy_context_selection:
        evidence["conditions"]["output"] = ("The alternate PDF retains a rectangle after an inside press during gated compilation. "
                                              "Measure the outside press, supersede the queued menu and finish the real build.")
        evidence["conditions"]["settledMS"] = "Through the superseding source selection, complete compilation, and deferred workspace work"
        del evidence["conditions"]["live"]
    (run / "native.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(differences, indent=2), flush=True)


if __name__ == "__main__":
    main()
