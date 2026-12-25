#!/usr/bin/env python3
"""Test editing and undo across two live Markdown tables in one source document."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import shutil
from statistics import median
import subprocess
import tempfile

from run import FIXTURE, HERE, ROOT


def trial(executable, bridge, folder, baseline, mode=None, *, earlier=False):
    folder.mkdir()
    file = folder / FIXTURE.name
    original = FIXTURE.read_bytes()
    if mode == "--close-table-tab":
        original = original.replace(b"| B11 | Bravo |", b"| B11 | Bravo $x^2$ |")
    file.write_bytes(original)
    initial_time = file.stat().st_mtime_ns
    home = folder / "home"
    gate = folder / "gate"
    home.mkdir()
    gate.mkdir()
    environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
                       TEXEED_MAC_BRIDGE=str(HERE / "table_order_gate.py"), TEXEED_TABLE_HISTORY_GATE=str(gate),
                       TEXEED_TABLE_HISTORY_REAL_BRIDGE=str(bridge))
    flags = (["--baseline"] if baseline else []) + ([mode] if mode else []) + (["--earlier"] if earlier else [])
    result = subprocess.run([executable, file, "--cross-table-history", *flags], env=environment, capture_output=True,
                            text=True, timeout=35)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"{folder.name}: {result.stderr}")
    assert file.read_bytes() == original and file.stat().st_mtime_ns == initial_time
    return json.loads(result.stdout)


def source_history(executable, bridge, folder, baseline):
    results = {}
    for entry in ("keyboard", "context"):
        for earlier in (False, True):
            name = entry + ("-earlier" if earlier else "-clean")
            value = trial(executable, bridge, folder / name, baseline, "--source-" + entry, earlier=earlier)
            if not baseline:
                assert value["input"]["enabled"] and value["input"]["handled"], value
                assert value["during"]["pending"] and value["during"]["olderParagraphStillEdited"] == earlier, value
                after = value["after"]
                assert not after["newCellInSource"] and after["olderParagraphStillEdited"] == earlier, value
                assert not after["pending"] and after["sourceResponder"] and after["canRedo"], value
            results[name] = value
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--source-root", type=Path, default=ROOT)
    parser.add_argument("--baseline", action="store_true")
    parser.add_argument("--source-history", action="store_true", help="Use Undo in the document while a table edit is pending")
    parser.add_argument("--paired-before", type=Path)
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-markdown-cross-table")
    args = parser.parse_args()
    if args.paired_before and (not args.binary or args.baseline or args.samples < 1):
        parser.error("paired mode requires the two existing probe binaries")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(folder, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    source = args.source_root.resolve()
    flags = ("-O", "-j", "6")
    if args.source_history and not args.binary:
        swift = Path("src/TeXeed.Mac/Sources/TeXeedMac")
        probe_source = folder / "test-source"
        shutil.copytree(source / swift, probe_source / swift)
        delegate = probe_source / swift / "AppDelegate.swift"
        contents = delegate.read_text()
        signature = "    private func configureMenu()"
        assert contents.count(signature) == 1
        delegate.write_text(contents.replace(signature, "    func configureMenu()"))
        source = probe_source
        flags += ("-D", "MARKDOWN_SOURCE_HISTORY")
    executable = args.binary.resolve() if args.binary else build(source, folder, "Probe.swift", flags, foreground=False)
    bridge = args.bridge.resolve()
    evidence = dict(fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest())
    if args.paired_before:
        pairs = []
        for index in range(args.samples + 1):
            versions = [("baseline", args.paired_before.resolve(), True), ("candidate", executable, False)]
            if index % 2:
                versions.reverse()
            pair = {label: {"overlap": trial(path, bridge, folder / f"{index}-{label}", baseline),
                            "ordered": trial(path, bridge, folder / f"{index}-{label}-ordered", baseline, "--ordered-input")}
                    for label, path, baseline in versions}
            if index:
                pairs.append(pair)
            print(f"Paired {index}/{args.samples}", flush=True)
        keys = ("settlementMS", "firstUndoMS", "netLiveHeapAfter300MS", "visibleControls")
        evidence.update(pairs=pairs, medians={mode: {key: dict(baseline=median(pair["baseline"][mode][key] for pair in pairs),
            candidate=median(pair["candidate"][mode][key] for pair in pairs),
            pairedDelta=median(pair["candidate"][mode][key] - pair["baseline"][mode][key] for pair in pairs)) for key in keys}
            for mode in ("overlap", "ordered")})
    else:
        if not args.baseline or not args.source_history:
            evidence.update(history=trial(executable, bridge, folder / "history", args.baseline),
                            earlyUndo=trial(executable, bridge, folder / "early-undo", args.baseline, "--undo-while-pending"),
                            closeTab=trial(executable, bridge, folder / "close-tab", args.baseline, "--close-table-tab"))
        if args.source_history:
            evidence["afterEscape"] = source_history(executable, bridge, folder, args.baseline)
    (folder / "evidence.json").write_text(json.dumps(evidence, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(evidence.get("medians", evidence), ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
