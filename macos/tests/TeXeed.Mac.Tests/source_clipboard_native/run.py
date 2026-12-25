#!/usr/bin/env python3
"""Exercise native document clipboard commands with an isolated AppKit pasteboard."""

import argparse
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = b"\xff\xfe" + "甲😀一\r\n乙\t二\r\n\r\n丙三".encode("utf-16-le")
GUTTER_FIXTURE = b"\\documentclass{article}\n\\begin{document}\nFirst source line.\nSecond source line.\n\\end{document}"
FIXTURES = {
    f"{stem}.{extension}": content
    for stem, content in (("without-final-newline", FIXTURE), ("with-final-crlf", FIXTURE + "\r\n".encode("utf-16-le")))
    for extension in ("tex", "md")
}


def build(source, stage, sample, *, optimized=False):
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
    flags = ("-O", "-j", "4") if optimized else ()
    return build_probe(stage, sample, "Probe.swift", flags, foreground=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/source-clipboard/native")
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--measure-multicaret", action="store_true", help="Benchmark Copy with two empty carets")
    parser.add_argument("--baseline", default="ecfd5a9")
    parser.add_argument("--context-caret", action="store_true")
    parser.add_argument("--context-caret-before", action="store_true")
    parser.add_argument("--hidden-menu", action="store_true")
    parser.add_argument("--gutter-context", action="store_true")
    parser.add_argument("--gutter-context-before", action="store_true")
    parser.add_argument("--keyboard-context", action="store_true", help="Open the source context with Shift+F10")
    parser.add_argument("--keyboard-context-before", action="store_true")
    parser.add_argument("--typing-pairs", action="store_true")
    parser.add_argument("--typing-pairs-before", action="store_true")
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--build-only", action="store_true")
    args = parser.parse_args()
    typing = args.typing_pairs or args.typing_pairs_before
    keyboard_context = args.keyboard_context or args.keyboard_context_before
    optimized = args.context_caret or args.gutter_context or args.gutter_context_before or typing or keyboard_context
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    candidate = args.candidate_probe or build(ROOT / SWIFT, run / "candidate-input", run / "candidate", optimized=optimized)
    if args.build_only:
        print("Candidate probe:", candidate)
        if not args.measure:
            return

    gutter = args.gutter_context or args.gutter_context_before
    hidden = args.context_caret or args.context_caret_before or args.hidden_menu or gutter or typing or keyboard_context
    source_context = gutter or keyboard_context
    fixtures = {"main.tex": GUTTER_FIXTURE} if source_context else FIXTURES

    def probe(binary, sample, flags=()):
        sample.mkdir()
        for name, contents in fixtures.items():
            (sample / name).write_bytes(contents)
        file = sample / ("main.tex" if source_context else "without-final-newline.tex")
        home = sample / "home"
        home.mkdir()
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(sample / "core"),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        hidden_flag = ("--hidden-menu",) if hidden else ()
        result = subprocess.run([binary.resolve(), file, *flags, *hidden_flag], env=env, text=True, stdout=subprocess.PIPE, timeout=35)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        assert all((sample / name).read_bytes() == contents for name, contents in fixtures.items())
        return result.stdout

    if not args.build_only:
        if typing:
            scenario = ("--typing-pairs-before",) if args.typing_pairs_before else ("--typing-pairs",)
        elif keyboard_context:
            scenario = ("--keyboard-context-before",) if args.keyboard_context_before else ("--keyboard-context",)
        elif gutter:
            scenario = ("--gutter-context-before",) if args.gutter_context_before else ("--gutter-context",)
        else:
            scenario = ("--context-caret",) if args.context_caret else ("--context-caret-before",) if args.context_caret_before else ()
        (run / "functional.log").write_text(probe(candidate, run / "functional", scenario), encoding="utf-8")
    if args.measure:
        baseline = args.baseline_probe
        if baseline is None:
            previous = run / "previous"
            previous.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.baseline, str(SWIFT)), cwd=ROOT)
            subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
            baseline = build(previous / SWIFT, run / "baseline-input", run / "baseline", optimized=optimized)
        if args.build_only:
            print("Baseline probe:", baseline)
            return
        variants = [("baseline", baseline), ("candidate", candidate)]

        def pairs(mode):
            samples = []
            for index in range(args.measure + 1):
                pair = {}
                for name, binary in variants[::(-1 if index % 2 else 1)]:
                    baseline_mode = {"--gutter-context": "--gutter-context-before", "--typing-pairs": "--typing-pairs-before",
                                 "--keyboard-context": "--keyboard-context-before"}.get(mode, mode)
                    flags = (baseline_mode,) if name == "baseline" else (mode,)
                    raw = probe(binary, run / f"{mode[2:]}-{index:02}-{name}", flags)
                    pair[name] = json.loads(raw)
                if index:
                    samples.append(pair)
            return samples

        if typing:
            report = {"baselineCommit": args.baseline, "warmupPairs": 1, "pairs": pairs("--typing-pairs")}
        elif keyboard_context:
            report = {"baselineCommit": args.baseline, "warmupPairs": 1,
                      "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
                      "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                      "pairs": pairs("--keyboard-context")}
            assert not any(sample["foregroundChanged"] for pair in report["pairs"] for sample in pair.values())
        elif gutter:
            report = {"baselineCommit": args.baseline, "warmupPairs": 1, "pairs": pairs("--gutter-context")}
        elif args.context_caret:
            report = {
                "baselineCommit": args.baseline,
                "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
                "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                "keyboard": pairs("--measure-context-caret"),
                "mouse": pairs("--measure-context-caret-mouse"),
            }
            for scenario in ("keyboard", "mouse"):
                for pair in report[scenario]:
                    assert pair["baseline"]["caret"] == 1 and pair["baseline"]["clipboard"] == "甲一文本\r\n"
                    assert pair["candidate"]["caret"] == 7 and pair["candidate"]["clipboard"] == "乙二文本\r\n"
                    for field in ("menuItems", "editorVisibleViews", "taggedLine"):
                        assert pair["baseline"][field] == pair["candidate"][field]
        else:
            report = pairs("--measure-multicaret" if args.measure_multicaret else "--measure")
        (run / "performance.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
