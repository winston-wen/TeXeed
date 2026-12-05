#!/usr/bin/env python3
"""Exercise native document clipboard commands with an isolated AppKit pasteboard."""

import argparse
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = b"\xff\xfe" + "甲😀一\r\n乙\t二\r\n\r\n丙三".encode("utf-16-le")
FIXTURES = {
    f"{stem}.{extension}": content
    for stem, content in (("without-final-newline", FIXTURE), ("with-final-crlf", FIXTURE + "\r\n".encode("utf-16-le")))
    for extension in ("tex", "md")
}


def build(source, stage, sample):
    inputs = stage / SWIFT
    shutil.copytree(source, inputs)
    source_file = inputs / "SourceEditor.swift"
    contents = source_file.read_text()
    assert "NSPasteboard.general" in contents
    # Only the frozen probe redirects explicit SourceEditor pasteboard accesses.
    source_file.write_text(contents.replace("NSPasteboard.general", "SourceClipboardProbePasteboard.board") + """
@MainActor func sourceClipboardProbeRanges(_ view: NSTextView) -> [NSRange] {
    (view as? EditorTextView)?.annotationRanges ?? []
}
""")
    shutil.copy2(HERE / "Probe.swift", stage / "Probe.swift")
    build_probe = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build_probe.__globals__["HERE"] = stage
    return build_probe(stage, sample, "Probe.swift")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/source-clipboard/native")
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--measure-multicaret", action="store_true", help="Benchmark Copy with two empty carets")
    parser.add_argument("--baseline", default="ecfd5a9")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    candidate = build(ROOT / SWIFT, run / "candidate-input", run / "candidate")

    def probe(binary, sample, flags=()):
        sample.mkdir()
        for name, contents in FIXTURES.items():
            (sample / name).write_bytes(contents)
        file = sample / "without-final-newline.tex"
        home = sample / "home"
        home.mkdir()
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(sample / "core"),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        result = subprocess.run([binary, file, *flags], env=env, text=True, stdout=subprocess.PIPE, timeout=35)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        assert all((sample / name).read_bytes() == contents for name, contents in FIXTURES.items())
        return result.stdout

    (run / "functional.log").write_text(probe(candidate, run / "functional"), encoding="utf-8")
    if args.measure:
        previous = run / "previous"
        previous.mkdir()
        archive = subprocess.check_output(["git", "archive", args.baseline, str(SWIFT)], cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        baseline = build(previous / SWIFT, run / "baseline-input", run / "baseline")
        pairs = []
        variants = [("baseline", baseline), ("candidate", candidate)]
        mode = "--measure-multicaret" if args.measure_multicaret else "--measure"
        for index in range(args.measure + 1):
            pair = {}
            for name, binary in variants[::(-1 if index % 2 else 1)]:
                raw = probe(binary, run / f"{index:02}-{name}", (mode,))
                pair[name] = json.loads(raw)
            if index:
                pairs.append(pair)
        (run / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
