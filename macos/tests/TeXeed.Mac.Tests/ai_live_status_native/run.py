#!/usr/bin/env python3
"""Measure the AppKit in-turn live status without calling a remote service."""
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
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"

def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--baseline")
    cli.add_argument("--baseline-executable", type=Path)
    cli.add_argument("--executable", type=Path)
    cli.add_argument("--debug", action="store_true")
    cli.add_argument("--pairs", type=int, default=0)
    modes = cli.add_mutually_exclusive_group()
    modes.add_argument("--decision", action="store_true", help="exercise the practice decision footer")
    modes.add_argument("--retry", action="store_true", help="exercise the stopped reply footer")
    args = cli.parse_args()
    source = "Retry.swift" if args.retry or args.decision else "Probe.swift"
    args.output.mkdir(parents=True, exist_ok=True)
    here = Path(tempfile.mkdtemp(prefix="reply-foot-", dir=args.output.resolve()))
    print("Evidence:", here, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-Onone", "-j", "8") if args.debug else ("-O", "-j", "5")
    apps = {"candidate": args.executable or build(ROOT, here/"candidate", source, flags, foreground=False)}
    if args.baseline_executable:
        apps["baseline"] = args.baseline_executable
    elif args.baseline:
        ref = here / "snapshot"
        ref.mkdir()
        data = subprocess.check_output(mac_history.archive(args.baseline, SOURCE), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", ref], input=data, check=True)
        apps["baseline"] = build(ref, here/"baseline", source, flags, foreground=False)
    for exe in apps.values():
        fonts = exe.parent.parent/"Resources/Assets/Fonts"
        fonts.mkdir(parents=True, exist_ok=True)
        face = ROOT/"src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf"
        if not (fonts/face.name).is_file():
            shutil.copy2(face, fonts)
    pairs = []
    for i in range(args.pairs+1):
        row = {}
        for label, exe in list(apps.items())[::(-1 if i%2 else 1)]:
            home = here/f"{i}-{label}"
            home.mkdir()
            env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home/"core"))
            # Validate the candidate during warmup, then time the same sampling path on both sides.
            record = label == "baseline" or ((args.retry or args.decision) and i > 0)
            command = [exe.resolve(), *(["--record"] if record else [])]
            if args.decision:
                command.append("--decision")
            value = subprocess.run(command, env=env, capture_output=True, text=True, timeout=25)
            (home/"run.log").write_text(value.stderr)
            if value.returncode:
                print(value.stderr, flush=True)
                value.check_returncode()
            row[label] = json.loads(value.stdout)
        if i:
            pairs.append({name:data["measurement"] for name,data in row.items()})
        else:
            (here/"geometry.json").write_text(json.dumps(row, indent=2)+"\n")
        print("PASS live status", i, flush=True)
    if pairs:
        (here/"paired.json").write_text(json.dumps(pairs, indent=2)+"\n")

if __name__ == "__main__":
    main()
