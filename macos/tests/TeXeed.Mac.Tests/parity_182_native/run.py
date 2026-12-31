"""Compare the same AppKit paths with a historical Mac build in private homes."""
import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.append(str(HERE.parent))
import mac_history

def build(root, folder, probe):
    helper = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    helper.__globals__["HERE"] = HERE
    return helper(root, folder, probe + ".swift", ("-DGIF_PLAYER",) if root == ROOT and probe == "GIF" else (), foreground=False)

def check_parser(bridge):
    for text in ("- item\n$$\nx\n$$", "1. item\r\n\r\n\\[\r\nx\\]",
                 "1. outer\n   - inner\n\n   $$\n   x\n   $$", "> 1. item\n>\n> $$\n> x\n> $$"):
        reply = json.loads(subprocess.check_output([bridge], input=json.dumps(dict(command="markdownLayout", text=text)).encode()))
        assert [b["value"] for b in reply["result"]["blocks"] if b["kind"] == "math"] == ["x"], reply

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--probe", default="Markdown")
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--revision", default="ff1d600c")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--old-binary", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix=args.probe+"-"))
    print(run, flush=True)
    if args.probe == "Markdown":
        check_parser(args.bridge)
    variants = []
    if args.previous:
        previous = run / "snapshot"
        previous.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", previous], check=True, input=subprocess.check_output(
            mac_history.archive(args.revision, "src/TeXeed.Mac/Sources/TeXeedMac")))
        variants.append(("baseline", args.old_binary or build(previous, run/"old", args.probe), args.previous))
    variants.append(("candidate", args.binary or build(ROOT, run/"new", args.probe), args.bridge))
    rows = []
    for index in range(args.rounds + int(args.rounds > 1)):
        for name, binary, runtime in variants[::(-1 if index % 2 else 1)]:
            path = run / f"{index}-{name}"
            path.mkdir()
            env = dict(os.environ, HOME=str(path), CFFIXED_USER_HOME=str(path), TEXEED_HOME=str(path/"state"),
                       TEXEED_MAC_BRIDGE=str(runtime.resolve()))
            raw = subprocess.check_output([binary, path, name], env=env, timeout=60)
            rows.append(dict(variant=name, round=index, warmup=index==0 and args.rounds>1, **json.loads(raw)))
            print(rows[-1], flush=True)
            (run/"samples.json").write_text(json.dumps(rows, indent=2, ensure_ascii=False)+"\n")
if __name__ == "__main__":
    main()
