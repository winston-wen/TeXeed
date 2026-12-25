"""Compare two native composer popup implementations in isolated AppKit windows."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile

from run import ROOT, build

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("--baseline", default="3953007a")
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--reuse", type=Path)
    cli.add_argument("--rounds", type=int, default=7)
    args = cli.parse_args()
    output = args.output.resolve()
    output.mkdir(exist_ok=True, parents=True)
    work = Path(tempfile.mkdtemp(dir=output))
    print(work, flush=True)
    if args.reuse:
        binaries = {v: args.reuse.resolve() / v / "ComposerModelsProbe.app/Contents/MacOS/ComposerModelsProbe"
                    for v in ("before", "candidate")}
    else:
        source = work / "reference"
        source.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, "src/TeXeed.Mac"), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", source], input=archive, check=True)
        with ThreadPoolExecutor(2) as pool:
            jobs = {v: pool.submit(build, tree, work / v) for v, tree in (("before", source), ("candidate", ROOT))}
            binaries = {v: job.result() for v, job in jobs.items()}
    fonts = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
    local = all((fonts / name).is_file() for name in ("msyh.ttc", "segoeui.ttf"))
    result = dict(baseline=args.baseline, windowsFonts=local, pairs=[], geometry={})
    for round_id in range(args.rounds + 1):
        pair = {}
        for v in list(binaries)[::(-1 if round_id % 2 else 1)]:
            home = work / f"{round_id}-{v}"
            home.mkdir()
            if local:
                link = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
                link.parent.mkdir(parents=True)
                link.symlink_to(fonts, target_is_directory=True)
            flags = ["--picker"]
            if local:
                flags.append("--windows-fonts")
            if v == "before" or round_id:
                flags.append("--record")
            proc = subprocess.run([binaries[v], *flags], env=dict(os.environ, CFFIXED_USER_HOME=str(home),
                                  TEXEED_HOME=str(home / "state")), capture_output=True, timeout=30)
            (home / "run.log").write_bytes(proc.stderr)
            if proc.returncode or b"Unable to simultaneously satisfy constraints" in proc.stderr:
                raise RuntimeError(proc.stderr.decode())
            sample = json.loads(proc.stdout)
            if not round_id:
                result["geometry"][v] = sample["records"]
            pair[v] = sample["metrics"]
        if round_id:
            result["pairs"].append(pair)
    (work / "paired.json").write_text(json.dumps(result, indent=2) + "\n")
    print("PASS", args.rounds, "pairs")


if __name__ == "__main__":
    main()
