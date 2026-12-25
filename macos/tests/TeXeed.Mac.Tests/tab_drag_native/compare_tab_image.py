#!/usr/bin/env python3
"""Compare native WindowServer handoff for the single production tab source."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import re
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
FILE = "src/TeXeed.Mac/Sources/TeXeedMac/AdditionalPDFDocks.swift"


def build(source, output):
    marker = "@MainActor\nfinal class PDFDockTab: NSButton, NSDraggingSource"
    tab = source[source.index(marker):]
    assert re.search(r"\n}\s*$", tab)
    paste_type = next(line for line in source.splitlines() if "static let dragType = " in line)
    launch = "beginDraggingSession(with: [item], event: next, source: self)"
    assert tab.count(launch) == 1
    # The class is used verbatim; only record the exact handoff into real AppKit.
    tab = tab.replace(launch, "TabImageSessionProbe.begin(self, item: item, event: next)")
    output.mkdir()
    production = output / "ProductionTab.swift"
    production.write_text("import AppKit\nenum AdditionalPDFDocks {\n" + paste_type + "\n}\n" + tab)
    exe = output / "TabImageSessionProbe"
    subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "5", "-parse-as-library", "-module-cache-path",
                    str(output.parent / "modules"), str(production), str(HERE / "TabImageSessionProbe.swift"), "-o", str(exe)],
                   check=True)
    return exe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="e753bfb")
    parser.add_argument("--candidate-file", type=Path, default=REPO / FILE)
    parser.add_argument("--baseline-file", type=Path)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-tab-image")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument("--before-binary", type=Path)
    parser.add_argument("--candidate-binary", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print("Evidence:", out, flush=True)
    previous = args.baseline_file.read_text() if args.baseline_file else subprocess.check_output(
        ["git", "show", mac_history.source(f"{args.baseline}:{FILE}")], text=True, cwd=REPO)
    candidate = args.candidate_file.read_text()
    binaries = {
        "baseline": args.before_binary or build(previous, out / "baseline"),
        "candidate": args.candidate_binary or build(candidate, out / "candidate"),
    }
    if args.compile_only:
        print(binaries, flush=True)
        return

    pairs = []
    for round in range(args.pairs + 1):
        order = ("baseline", "candidate") if round % 2 == 0 else ("candidate", "baseline")
        pair = {}
        for variant in order:
            flags = ["--expect-tab-bitmap"] if variant == "baseline" else []
            pair[variant] = json.loads(subprocess.check_output([binaries[variant].resolve(), *flags], timeout=10, text=True))
        if round:
            pairs.append(pair)
    data = {
        "baseline": args.baseline,
        "candidateSourceSHA256": hashlib.sha256(candidate.encode()).hexdigest(),
        "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "os": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
        "warmupPairs": 1,
        "pairs": pairs,
    }
    (out / "session.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
