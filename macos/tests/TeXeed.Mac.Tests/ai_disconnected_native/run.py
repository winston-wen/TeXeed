"""Exercise disconnected composer controls without contacting a provider."""
import argparse
from concurrent.futures import ThreadPoolExecutor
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
view = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
storage = runpy.run_path(str(HERE.parent / "ai_history_bridge.py"))
ROOT, SOURCE, build = (view[k] for k in ("ROOT", "SOURCE", "build"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--baseline")
    parser.add_argument("--existing", type=Path)
    parser.add_argument("--pairs", type=int, default=5)
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="disconnected-"))
    print(run, flush=True)
    sources = {"after": ROOT / SOURCE}
    if args.baseline:
        sources["before"] = run / "old" / SOURCE
        if not args.existing:
            (run / "old").mkdir()
            subprocess.run(["tar", "-xf", "-", "-C", run / "old"], input=subprocess.check_output(
                mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT), check=True)
    if args.existing:
        programs = {k: next((args.existing / k).glob("*.app/Contents/MacOS/TeXeedReadingViewportProbe")) for k in sources}
    else:
        with ThreadPoolExecutor() as pool:
            jobs = {k: pool.submit(build, run, src, k, HERE / "Probe.swift") for k, src in sources.items()}
            programs = {k: job.result() for k, job in jobs.items()}
    report = []
    for i in range(args.pairs + 1 if args.baseline else 1):
        pair = {}
        for key in (list(programs) if i % 2 else reversed(programs)):
            folder = run / f"{i}-{key}"
            home = folder / "home"
            home.mkdir(parents=True)
            project = folder / "project"
            draft = "一二三四五\n甲乙丙丁戊\n三\n四\n五"
            path = storage["seed"](folder / "core", project, [storage["conversation"]("root", "离线", draft=draft)], "root")
            result = subprocess.run([programs[key], project] + (["--baseline"] if key == "before" else []),
                                    env=dict(os.environ, TEXEED_HOME=str(folder / "core"), CFFIXED_USER_HOME=str(home),
                                             TEXEED_MAC_BRIDGE=str(args.bridge.resolve())),
                                    text=True, capture_output=True, timeout=20)
            (folder / "appkit.log").write_text(result.stderr)
            if result.returncode:
                raise RuntimeError(result.stderr[:1200])
            pair[key] = json.loads(result.stdout.splitlines()[-1])
            row = json.loads(path.read_bytes())["Conversations"][0]
            assert row["Draft"] == draft and not row["Turns"] and row["FutureConversation"]["preserve"]
        report.append(pair)
        print(i, pair, flush=True)
    (run / "report.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
