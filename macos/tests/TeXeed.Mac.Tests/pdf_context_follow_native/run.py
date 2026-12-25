#!/usr/bin/env python3
"""Replay current-PDF secondary input against a real pending SyncTeX result."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys
import platform
import shutil
import statistics
import subprocess
import tempfile
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = ROOT / "tests/performance-fixtures/workspace-entry-routing/B.tex"
METRICS = ("dispatchMS", "followSettledMS", "menuReadyMS", "settledMS",
           "menuLiveBytes", "settledLiveBytes", "visibleControls")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def replace_once(text, original, replacement):
    if text.count(original) != 1:
        raise ValueError(f"Probe seam changed: {original}")
    return text.replace(original, replacement, 1)


def compile_probe(destination, *, revision=None):
    destination.mkdir()
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCES)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", destination], input=archive, check=True)
    else:
        shutil.copytree(ROOT / SOURCES, destination / SOURCES)
    source_directory = destination / SOURCES
    preview = source_directory / "PDFPreview.swift"
    preview_source = replace_once(preview.read_text(),
        "            makeContextMenu(source: press.location).popUp(positioning: nil, at: viewer.convert(point, from: nil), in: viewer)",
        "            PDFContextProbeCapture.record(makeContextMenu(source: press.location), at: point, page: press.location?.page)")
    # A Quartz wheel event has no window number; do not foreground the hidden test window.
    preview.write_text(replace_once(preview_source, "event.window == nil, window.isKeyWindow {",
        'event.window == nil, (window.isKeyWindow || CommandLine.arguments.contains("--bidirectional")) {'))

    delegate = source_directory / "AppDelegate.swift"
    source = delegate.read_text()
    source = source[:source.index("@main struct TeXeedMain")] + source[source.index("@MainActor final class AppDelegate"):]
    for foreground in ("        NSApp.activate(ignoringOtherApps: true)\n",
                       "        window.makeKeyAndOrderFront(nil)\n",
                       "        if !flag { window.makeKeyAndOrderFront(nil) }\n",
                       '        window.setFrameAutosaveName("TeXeed Main")\n'):
        source = source.replace(foreground, "")
    source = replace_once(source, "private let defaults = UserDefaults.standard",
        'private let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TEXEED_KEY_PROBE_DEFAULTS"]!)!')
    source = replace_once(source, "        state.onError = { [weak self] in self?.present($0) }",
        '        state.onError = { fputs("Bridge: \\($0)\\n", stderr) }')
    forward = next(line for line in source.splitlines()
                   if line.startswith("                let point = try await state.forward(source, viewport:") and
                   ("followsViewport" in line or "!manual" in line))
    delegate.write_text(replace_once(source, forward, forward + "\n                await PDFContextFollowGate.capture(point)") + """
extension AppDelegate {
    var probeReady: Bool { state.entry != nil && !state.building && !state.opening }
    var probeState: String { state.status }
    var probeSync: Task<Void, Never>? { syncTask }
    func probeQueueSync() { state.followMode = 1; scheduleSync(manual: false) }
    func probeStopFollowing() { state.followMode = 0; syncTask?.cancel(); isPDFReadingManually = false }
    func probeWaitForPersistence() async { await persistenceTask?.value }
    func probeFollowMode(_ mode: Int) { state.followMode = mode }
    func probeOpenChat() { aiConversation() }
    func probeShowSource(_ path: String) { selectSource(path) }
    func probeShowPDF(_ path: String) { selectPreview(path) }
    func probePoint(_ path: String, line: Int) async throws -> PDFPoint? {
        try await state.forward(SourcePoint(path: path, line: line, column: 1), viewport: false)
    }
    func probeSource(_ point: PDFPoint) async throws -> SourcePoint? { try await state.inverse(point) }
}
""")
    cache = destination / "module-cache"
    binary = destination / "probe"
    subprocess.run(["xcrun", "swiftc", "-module-cache-path", cache, "-Xcc", f"-fmodules-cache-path={cache}",
                    "-swift-version", "5", "-O", "-j", "5", "-parse-as-library",
                    *sorted(source_directory.glob("*.swift")), HERE / "Probe.swift", "-o", binary],
                   check=True, timeout=210)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--baseline", default="0e35b6f7")
    parser.add_argument("--legacy-control", action="store_true", help="Compare with an old build lacking bidirectional follow")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pairs", type=int, default=0, help="After the functional pair, run an even-order series")
    parser.add_argument("--reuse", type=Path, help="Reuse the baseline/candidate from a matching functional run")
    parser.add_argument("--tab-reading", action="store_true")
    parser.add_argument("--bidirectional", action="store_true")
    args = parser.parse_args()
    if args.pairs < 0:
        parser.error("the pair count cannot be negative")
    bridge = args.bridge.resolve(strict=True)
    baseline = subprocess.check_output(["git", "rev-parse", args.baseline + "^{commit}"], cwd=ROOT, text=True).strip()
    fixture = FIXTURE.read_bytes()
    if args.tab_reading:
        pages = "".join(r"\newpage Page %d.\par\vspace{12cm} Bottom %d.\par" % (n, n) for n in range(4, 15))
        fixture = fixture.replace(rb"\end{document}", pages.encode() + rb"\end{document}")
    if args.bidirectional:
        # Keep the same three rendered pages, but give each source target
        # enough context to reach the center of the editor independently.
        for marker in (b"{\\LARGE BRAVO-THREE-PAGES}", b"\\newpage\\section*{BRAVO-PAGE-TWO}",
                       b"\\newpage\\section*{BRAVO-PAGE-THREE}"):
            fixture = fixture.replace(marker, b"% source context\n" * 36 + marker, 1)
    snapshot = {"baseline": baseline, "fixtureSHA256": sha(fixture), "bridgeSHA256": sha(bridge.read_bytes()),
                "candidateProductSHA256": {p.name: sha(p.read_bytes()) for p in sorted((ROOT / SOURCES).glob("*.swift"))},
                "probeSHA256": sha((HERE / "Probe.swift").read_bytes())}
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    if args.reuse:
        build = args.reuse.resolve(strict=True)
        prior = json.loads((build / "snapshot.json").read_text())
        # The probes use the explicit runtime path for each execution; they do not embed the bridge.
        assert all(prior.get(key) == value for key, value in snapshot.items() if key != "bridgeSHA256"), \
            "Reused binaries differ from the product, probe or fixture"
    else:
        build = run
        with ThreadPoolExecutor(max_workers=2) as pool:
            original = pool.submit(compile_probe, build / "baseline", revision=baseline)
            candidate = pool.submit(compile_probe, build / "candidate")
            original.result()
            candidate.result()
    (run / "snapshot.json").write_text(json.dumps(snapshot, indent=2) + "\n")

    def execute(version, name):
        directory = run / f"{name}-{version}"
        home = directory / "home"
        home.mkdir(parents=True)
        tex = directory / "B.tex"
        tex.write_bytes(fixture)
        environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(directory / "core"),
                           TEXEED_MAC_BRIDGE=str(bridge), TEXEED_KEY_PROBE_DEFAULTS=f"TeXeed.PDFContext.{uuid.uuid4().hex}")
        flags = ["--expect-parity"] if version == "candidate" or not args.legacy_control else []
        if version == "candidate":
            flags.append("--entry-export")
        if args.bidirectional:
            flags.append("--bidirectional")
        if args.tab_reading:
            flags.append("--tab-reading")
        process = subprocess.run([build / version / "probe", tex, *flags], env=environment,
                                 capture_output=True, text=True, timeout=45)
        (directory / "probe.log").write_text(process.stdout + process.stderr)
        if process.returncode:
            print(process.stderr, flush=True)
            process.check_returncode()
        assert tex.read_bytes() == fixture, "The isolated source changed"
        return json.loads(process.stdout)

    functional = {v: execute(v, "functional") for v in ("baseline", "candidate")}
    print("PASS real AppKit input and SyncTeX", flush=True)
    pairs = []
    for index in range(args.pairs):
        order = ("baseline", "candidate") if index % 2 == 0 else ("candidate", "baseline")
        rows = {v: execute(v, f"pair-{index + 1}") for v in order}
        pairs.append(rows)
        print(f"Pair {index + 1}/{args.pairs}: {', '.join(order)}", flush=True)
    metrics = ("dispatchMS", "settledMS", "settledLiveBytes", "visibleControls") if args.tab_reading else METRICS
    cases = ("ordinary", "hiddenReset", "manualZoom") if args.tab_reading else (("twoWay",) if args.bidirectional else ("paper", "blank"))
    summary = {case: {key: statistics.median(
        pair["candidate"][case][key] - pair["baseline"][case][key] for pair in pairs) for key in metrics}
        for case in cases} if pairs else {}
    payload = {key: snapshot[key] for key in ("baseline", "fixtureSHA256", "bridgeSHA256", "probeSHA256")}
    payload["environment"] = {"os": platform.mac_ver()[0], "machine": platform.machine(),
        "build": subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
        "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "conditions": ("Optimized AppKit/PDFKit and a real three-page TeX/SyncTeX fixture in an isolated hidden window. "
            "Native pointer, keyboard and phase-less mouse-wheel handlers; the isolated window stays in the background and the NSMenu popup is recorded. "
            "Baseline has no mode 3; its waits observe the no-op control, not an equivalent SyncTeX result." if args.bidirectional else
            "Optimized native AppKit and PDFKit in a hidden isolated window. The two input trials dispatch actual local NSEvent "
            "through NSApplication. Only the final visible NSMenu popup is replaced with recording. Real B.tex compile and first-page "
            "SyncTeX complete before the held result is released between down/up. The original two-second highlight cleanup is included.")}
    if args.bidirectional and not args.legacy_control:
        payload["environment"]["conditions"] = "Optimized AppKit and PDFKit with real three-page TeX and bidirectional SyncTeX on both builds. Hidden window, actual input handlers, menu presentation recorded."
    if args.tab_reading:
        payload["environment"]["conditions"] = "Isolated AppKit, 14-page TeX, real conversation tab. Hidden reset uses PDFKit goToFirstPage. Includes 350 ms settle."
    payload.update(warmup=functional, paired=pairs, pairedMedianDelta=summary)
    (run / "native.json").write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    if summary:
        print(json.dumps(summary, indent=2), flush=True)


if __name__ == "__main__":
    main()
