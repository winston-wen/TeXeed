#!/usr/bin/env python3
"""Open a real branch from the wide formula already used by the display-row probe."""
import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
COMMON = runpy.run_path(str(HERE.parent / "ai_display_formula_native/run.py"))
BUILD = COMMON["build"]
BUILD.__globals__["BUILD"].__globals__["HERE"] = HERE


def seed(directory):
    project, home = COMMON["seed"](directory)
    fixture = json.loads(COMMON["FIXTURE"].read_text())
    index = next((home / "ai/projects").glob("*.json"))
    notebook = json.loads(index.read_text())
    parent = notebook["Conversations"][0]
    turn = parent["Turns"][0]
    quote = "$$" + fixture["longTeX"] + "$$"
    anchor = dict(TurnId=turn["Id"], SegmentId=turn["Segments"][0]["Id"],
                  Offset=turn["Answer"].index(quote), Length=len(quote), Quote=quote, Revision="fixture",
                  PreviewKind="formula", PreviewNumber="19", PreviewSource=fixture["longTeX"].split("\\label{")[0])
    notebook["Conversations"].append(dict(Id="sent-empty-origin", ParentConversationId=parent["Id"],
        Title="曾发送过的分支", Draft="旧草稿", LastSentAt="2026-12-06T01:10:00Z", Turns=[], BranchAnchor=anchor))
    index.write_text(json.dumps(notebook, ensure_ascii=False))
    return project, home


def probe(binary, directory, bridge, baseline, measure):
    project, home = seed(directory)
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    flags = (["--baseline"] if baseline else []) + (["--measure"] if measure else [])
    with (directory / "native.json").open("w") as output, (directory / "native.log").open("w") as log:
        subprocess.run([binary.resolve(), project, COMMON["FIXTURE"], *flags], env=env,
                       stdout=output, stderr=log, check=True, timeout=28)
    return json.loads((directory / "native.json").read_text())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-draft-origin-formula")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="origin-", dir=args.output))
    print(directory, flush=True)
    if not args.pairs:
        probe(args.binary or BUILD(directory, args.before), directory, args.bridge, args.before, False)
    else:
        if not args.before:
            parser.error("--pairs needs the baseline revision")
        binaries = {
            "candidate": args.binary or BUILD(directory / "candidate-build"),
            "baseline": args.baseline_binary or BUILD(directory / "baseline-build", args.before),
        }
        for variant, binary in binaries.items():
            probe(binary, directory / f"warmup-{variant}", args.bridge, variant == "baseline", True)
        paired = []
        for index in range(args.pairs):
            order = ["baseline", "candidate"] if index % 2 == 0 else ["candidate", "baseline"]
            paired.append({variant: probe(binaries[variant], directory / f"{index}-{variant}", args.bridge,
                                          variant == "baseline", True) for variant in order})
        (directory / "pairs.json").write_text(json.dumps(paired, ensure_ascii=False, indent=2) + "\n")
