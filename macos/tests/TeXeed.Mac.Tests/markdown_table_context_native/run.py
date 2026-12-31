#!/usr/bin/env python3
"""Send native contextual clicks to the Windows Markdown table fixture on macOS."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = "\r\n".join((
    "这是普通段落：纯文字可以被选中。", "", "目标公式 $x^2 + 1$ 以及右边普通文字。", "",
    "| 项目 | 数值 |", "| --- | --- |", "| 表格选择 | **加粗单元** |", "", "末段用于把光标移开。", ""
))
FIXTURE = b"\xef\xbb\xbf" + SOURCE.encode()
FIXTURE_HASH = "acb9f27fc2055b52c631a6f8efaad155b54ca1a7195eeae1402f20b5a0416e37"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/markdown-table-context")
    parser.add_argument("--baseline", default="efb33bc")
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--measure", type=int, default=0)
    args = parser.parse_args()
    assert len(FIXTURE) == 216 and sha256(FIXTURE).hexdigest() == FIXTURE_HASH
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    if args.candidate:
        candidate = args.candidate
    else:
        # Exercise native pasteboard operations without replacing the user's clipboard.
        import shutil
        source = Path("src/TeXeed.Mac/Sources/TeXeedMac")
        snapshot = run / "isolated" / source
        shutil.copytree(ROOT / source, snapshot)
        for name in ("SourceEditor.swift", "MarkdownNativeTable.swift"):
            path = snapshot / name
            path.write_text(path.read_text().replace("NSPasteboard.general", "ProbeBoard.board")
                            .replace("copyTable(to: .general)", "copyTable(to: ProbeBoard.board)")
                            .replace("super.paste(sender)", "_ = readSelection(from: ProbeBoard.board)"))
        candidate = build(run / "isolated", run / "candidate", "Probe.swift", ("-DPARITY_TABLE",))

    def probe(binary, sample, flags=()):
        sample.mkdir()
        file = sample / "对照.MARKDOWN"
        file.write_bytes(FIXTURE)
        home = sample / "home"
        home.mkdir()
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(sample / "core"),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        result = subprocess.run([binary, file, *flags], env=env, text=True, stdout=subprocess.PIPE, timeout=35, check=True)
        print(result.stdout, end="", flush=True)
        assert file.read_bytes() == FIXTURE
        return result.stdout

    (run / "functional.log").write_text(probe(candidate, run / "fixture"), encoding="utf-8")
    if args.measure:
        previous = run / "previous"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, "src/TeXeed.Mac/Sources/TeXeedMac"), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        baseline = args.baseline_probe or build(previous, run / "baseline", "Probe.swift")
        variants = [("baseline", baseline), ("candidate", candidate)]
        pairs = []
        for index in range(args.measure + 1):
            pair = {}
            for name, binary in variants[::(-1 if index % 2 else 1)]:
                raw = probe(binary, run / f"{index:02}-{name}", ("--measure",))
                pair[name] = json.loads(raw)
            if index:
                pairs.append(pair)
        (run / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
