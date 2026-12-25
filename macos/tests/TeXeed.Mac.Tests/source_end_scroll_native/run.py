#!/usr/bin/env python3
"""Exercise native source scrolling and retain a paired AppKit record."""
import argparse
import concurrent.futures
import hashlib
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
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, default=ROOT.parent / "examples/ResearchNote")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-source-end-scroll")
    parser.add_argument("--baseline", default="e753bfb")
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--before-binary", type=Path)
    parser.add_argument("--candidate-binary", type=Path)
    parser.add_argument("--bridge", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", output, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O", "-j", "4", "-module-cache-path", str(output / "swiftcache"))
    binaries = {"baseline": args.before_binary, "candidate": args.candidate_binary}
    if args.pairs and not binaries["baseline"]:
        base = output / "previous"
        base.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, str(SOURCES)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", base], input=archive, check=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        pending = {}
        if not binaries["candidate"]:
            pending["candidate"] = pool.submit(build, ROOT, output / "candidate", "Probe.swift", flags, foreground=False)
        if args.pairs and not binaries["baseline"]:
            pending["baseline"] = pool.submit(build, base, output / "baseline", "Probe.swift", flags, foreground=False)
        for label, task in pending.items():
            binaries[label] = task.result()

    main = args.project.resolve() / "main.tex"
    digest = hashlib.sha256(main.read_bytes()).hexdigest()

    def sample(label, name):
        directory = output / name
        directory.mkdir()
        sample_file = directory / main.name
        sample_file.write_bytes(main.read_bytes())
        env = dict(os.environ, CFFIXED_USER_HOME=str(directory), TEXEED_HOME=str(directory / "state"))
        if args.bridge:
            env["TEXEED_MAC_BRIDGE"] = str(args.bridge.resolve())
        options = ["--baseline"] if label == "baseline" else []
        std = subprocess.check_output([binaries[label].resolve(), sample_file, *options], text=True, env=env, timeout=20)
        assert hashlib.sha256(sample_file.read_bytes()).hexdigest() == digest
        data = json.loads(std)
        assert data["frontUnchanged"]
        return data

    single = sample("candidate", "candidate-verify")
    (output / "functional.json").write_text(json.dumps(single, ensure_ascii=False, indent=2) + "\n")
    if not args.pairs:
        return
    samples = []
    for i in range(args.pairs + 1):
        labels = ["baseline", "candidate"] if i % 2 == 0 else ["candidate", "baseline"]
        pair = {label: sample(label, f"{i}-{label}") for label in labels}
        if i:
            samples.append(pair)
    result = {
        "baseline": args.baseline,
        "fixtureSHA256": digest,
        "warmupPairs": 1,
        "os": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
        "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "pairs": samples,
    }
    (output / "appkit.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    run()
