#!/usr/bin/env python3
"""Compare real cell input, newer body input and native history on two builds."""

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


def fixture(additional_rows=0):
    original = FIXTURE.read_text()
    if additional_rows:
        header, separator, row = "| First | Value |", "| --- | --- |", "| A11 | Alpha |"
        fields = " " + " | ".join(f"Extra{index}" for index in range(10)) + " |"
        row_end = " " + " | ".join(["---"] * 10) + " |"
        table = "\n".join([header + fields, separator + row_end, row + fields] +
                          [f"| row{number:04d} | $a+x$ |" + fields for number in range(additional_rows)])
        original = original.replace("\n".join([header, separator, row]), table)
    return b"\xef\xbb\xbf" + original.replace("\n", "\r\n").encode()


def build(root, folder):
    swift = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    scoped = folder / "test-source"
    shutil.copytree(root / swift, scoped / swift)
    app = scoped / swift / "AppDelegate.swift"
    signature = "    private func configureMenu()"
    contents = app.read_text()
    assert contents.count(signature) == 1
    app.write_text(contents.replace(signature, "    func configureMenu()"))
    compile_probe = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    compile_probe.__globals__["HERE"] = HERE
    return compile_probe(scoped, folder, "Probe.swift", ("-O", "-j", "6", "-D", "MARKDOWN_SOURCE_HISTORY"), foreground=False)


def trial(binary, folder, bridge, compiler=None, *, ordered=False, additional_rows=0, missing_compiler=False, before_table=False):
    folder.mkdir()
    file = folder / FIXTURE.name
    original = fixture(additional_rows)
    file.write_bytes(original)
    mtime = file.stat().st_mtime_ns
    home, gate = folder / "home", folder / "gate"
    home.mkdir()
    gate.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(HERE / "table_order_gate.py"), TEXEED_TABLE_HISTORY_GATE=str(gate),
               TEXEED_TABLE_HISTORY_REAL_BRIDGE=str(bridge))
    flags = ["--body-order"]
    if compiler:
        env["TEXEED_MAC_MARKDOWN_EDIT"] = str(compiler)
        flags.append("--native-commit")
    else:
        env.pop("TEXEED_MAC_MARKDOWN_EDIT", None)
    if ordered:
        flags.append("--ordered-input")
    if before_table:
        flags.append("--body-before-table")
    if additional_rows:
        flags.append("--wide-table")
    if missing_compiler:
        env["TEXEED_MAC_MARKDOWN_EDIT"] = str(folder / "missing.dylib")
        flags.append("--missing-compiler")
    result = subprocess.run([binary, file, *flags], env=env, capture_output=True, text=True, timeout=45)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    assert file.read_bytes() == original and file.stat().st_mtime_ns == mtime, folder
    if result.returncode:
        raise RuntimeError(f"{folder.name}: {result.stderr}")
    return json.loads(result.stdout)


def paired(args, selected, folder):
    modes = {"overlap": (False, 0), "wide-200": (True, 200), "wide-1000": (True, 1000)}
    result = {}
    for name, (ordered, rows) in modes.items():
        keys = ["coldFirstTableMS", "tableKeyMS", "netLiveHeapAfter300MS", "visibleControls"]
        keys += ["commitMS"] if rows else ["bodyKeyMS", "firstUndoMS"]
        pairs = []
        versions = [("baseline", args.paired_before.resolve(), None), ("candidate", selected, args.compiler)]
        for number in range(args.samples + 1):
            order = versions if number % 2 == 0 else reversed(versions)
            pair = {label: trial(binary, folder / f"{name}-{number}-{label}", args.bridge, compiler,
                                 ordered=ordered, additional_rows=rows) for label, binary, compiler in order}
            if number:
                pairs.append(pair)
            print(f"{name} {number}/{args.samples}", flush=True)
        medians = {key: {label: median(pair[label][key] for pair in pairs) for label, *_ in versions} for key in keys}
        for key in keys:
            medians[key]["pairedDelta"] = median(pair["candidate"][key] - pair["baseline"][key] for pair in pairs)
        result[name] = dict(fixtureSHA256=sha256(fixture(rows)).hexdigest(), paired=pairs, medians=medians)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=lambda path: Path(path).resolve(), required=True)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    parser.add_argument("--source-root", type=Path, default=ROOT)
    parser.add_argument("--binary", type=lambda path: Path(path).resolve())
    parser.add_argument("--paired-before", type=Path)
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--scenarios", nargs="+", choices=("overlap", "wide-200", "wide-1000", "before-table", "missing-compiler"))
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-markdown-body-order")
    args = parser.parse_args()
    if args.paired_before and (not args.compiler or args.samples < 1):
        parser.error("Pairing needs the candidate compiler and at least one pair")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(folder, flush=True)
    executable = args.binary or build(args.source_root, folder)
    if args.build_only:
        print(executable, flush=True)
        return
    if args.paired_before:
        result = paired(args, executable, folder)
    else:
        result = {name: trial(executable, folder / name, args.bridge, args.compiler, ordered=ordered,
                              additional_rows=rows, missing_compiler=missing, before_table=name == "before-table")
                  for name, ordered, rows, missing in [("overlap", False, 0, False),
                    ("wide-200", True, 200, False), ("wide-1000", True, 1000, False), ("before-table", False, 0, False),
                    ("missing-compiler", True, 0, True)]
                  if (not missing or args.compiler) and (not args.scenarios or name in args.scenarios)}
    (folder / "evidence.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({name: entry.get("medians", entry) for name, entry in result.items()}, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
