#!/usr/bin/env python3
"""Replay a PDF reading key against an actual queued SyncTeX request in a hidden window."""

import argparse
from concurrent.futures import ThreadPoolExecutor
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
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = ROOT / "tests/performance-fixtures/workspace-entry-routing/B.tex"


def build(destination, *, revision=None):
    destination.mkdir()
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCES)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", destination], input=archive, check=True)
    else:
        shutil.copytree(ROOT / SOURCES, destination / SOURCES)
    source_directory = destination / SOURCES
    preview = source_directory / "PDFPreview.swift"
    preview_source = preview.read_text()
    if "var onHorizontalKeyboardScroll" not in preview_source:
        preview.write_text(preview_source.replace("    var onUserScroll: (() -> Void)?",
                                                  "    var onHorizontalKeyboardScroll: (() -> Void)?\n    var onUserScroll: (() -> Void)?", 1))
    delegate = source_directory / "AppDelegate.swift"
    source = delegate.read_text()
    main = source.index("@main struct TeXeedMain")
    application = source.index("@MainActor final class AppDelegate", main)
    source = source[:main] + source[application:]
    for foreground in ("        NSApp.activate(ignoringOtherApps: true)\n",
                       "        window.makeKeyAndOrderFront(nil)\n",
                       "        if !flag { window.makeKeyAndOrderFront(nil) }\n",
                       '        window.setFrameAutosaveName("TeXeed Main")\n'):
        source = source.replace(foreground, "")
    source = source.replace("private let defaults = UserDefaults.standard",
                            'private let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TEXEED_KEY_PROBE_DEFAULTS"]!)!')
    source = source.replace("        state.onError = { [weak self] in self?.present($0) }",
                            '        state.onError = { fputs("Bridge: \\($0)\\n", stderr) }')
    forward = "                let point = try await state.forward(source, viewport: !manual && state.followMode == 2)"
    assert source.count(forward) == 1
    source = source.replace(forward, forward + "\n                await PDFKeyboardProbeGate.capture(point)")
    delegate.write_text(source + """
extension AppDelegate {
    var probeReady: Bool { state.entry != nil && !state.building && !state.opening }
    var probeState: String { state.status }
    var probeSync: Task<Void, Never>? { syncTask }
    var probeManualRead: Bool { isPDFReadingManually }
    func probeQueueSync() { state.followMode = 1; scheduleSync(manual: false) }
    func probeStopFollowing() { state.followMode = 0; syncTask?.cancel(); isPDFReadingManually = false }
    func probeWaitForPersistence() async { await persistenceTask?.value }
}
""")
    binary = destination / "probe"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-j", "6", "-parse-as-library",
                    *sorted(source_directory.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=210)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before", help="Compile a historical revision for paired measurement")
    parser.add_argument("--directions", action="store_true", help="Replay only directional steps, page distances and horizontal ownership")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-pdf-keyboard-reading")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The paired sample count must be positive")
    if not args.bridge.resolve().is_file():
        parser.error("No installed TeXeed bridge at that path")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        after_build = pool.submit(build, run / "candidate")
        before_build = pool.submit(build, run / "before", revision=args.before) if args.before else None
        candidate = after_build.result()
        baseline = before_build.result() if before_build else None

    original = FIXTURE.read_bytes()

    def execute(binary, name, historical=False):
        directory = run / name
        home = directory / "home"
        home.mkdir(parents=True)
        fixture = directory / FIXTURE.name
        fixture.write_bytes(original)
        environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(directory / "core"),
                           TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), TEXEED_KEY_PROBE_DEFAULTS=f"TeXeed.PDFKey.{uuid.uuid4().hex}")
        flags = (["--historical"] if historical else []) + (["--directions"] if args.directions else [])
        process = subprocess.run([binary, fixture, *flags], env=environment,
                                 capture_output=True, text=True, timeout=35)
        (directory / "probe.log").write_text(process.stdout + process.stderr, encoding="utf-8")
        if process.returncode:
            print(process.stderr, flush=True)
            process.check_returncode()
        assert fixture.read_bytes() == original
        return json.loads(process.stdout)

    def save(name, payload):
        (run / (name + ".json")).write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    save("functional", execute(candidate, "functional"))
    print("PASS native keyboard reading and actual delayed SyncTeX", flush=True)
    if not baseline:
        return
    save("baseline-functional", execute(baseline, "baseline-functional", historical=True))
    pairs = []
    for index in range(args.pairs + 1):
        order = [("before", baseline), ("candidate", candidate)]
        if index % 2:
            order.reverse()
        samples = {name: execute(binary, f"{index:02}-{name}", historical=name == "before") for name, binary in order}
        if index:
            pairs.append(samples)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    keys = ("dispatchMS", "settledMS", "liveBytesChanged", "visibleControls")
    if args.directions:
        differences = [
            {key: median(pair["candidate"]["geometries"][index][key] - pair["before"]["geometries"][index][key] for pair in pairs)
             for key in keys}
            for index in range(len(pairs[0]["candidate"]["geometries"]))
        ]
        conditions = "Native PDFKit with no window ordering, optimized Swift and actual TeX build. Per viewport, time six reading keys through position persistence and 60 ms. The held SyncTeX and key-flag checks run outside the timed sequences."
    else:
        differences = {stage: {key: median(pair["candidate"][stage][key] - pair["before"][stage][key] for pair in pairs)
                               for key in keys} for stage in ("plainEnd", "controlEnd", "repeatedEnd")}
        conditions = "Native PDFKit with no window ordering, optimized Swift and actual TeX build. Hold the real SyncTeX result until the chord has run. Settled includes releasing it, reading-position persistence and 60 ms."
    save("native", {"beforeCommit": args.before, "fixtureSHA256": sha256(original).hexdigest(),
                    "environment": {"macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                                    "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()},
                    "conditions": conditions,
                    "pairs": pairs, "pairedMedianChange": differences})
    print(json.dumps(differences, indent=2), flush=True)


if __name__ == "__main__":
    main()
