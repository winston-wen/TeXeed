#!/usr/bin/env python3
"""Verify actual AppKit queue labels and compare the manual unlock operation."""
from argparse import ArgumentParser
import json
import os
from pathlib import Path
import runpy
from statistics import median
import subprocess
from tempfile import mkdtemp

HERE = Path(__file__).resolve().parent
shared = runpy.run_path(str(HERE / "bridge.py"))
seed = shared["seed"]


def trial(probe, bridge, folder, wrapper, formula, expectation):
    project, core, store, gate = seed(folder, cached_formula=formula, include_queue=False)
    source = json.loads(store.read_text())["Conversations"][0]["Turns"][0]
    already_paused = expectation == "already-paused"
    queue = dict(Version=1, Paused=already_paused, Items=shared["queued_rows"](source))
    if already_paused:
        queue["PauseReason"] = shared["PREVIOUS_REASON"]
    (gate / "queued.json").write_text(json.dumps(queue, ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(wrapper),
               TEXEED_UNLOCK_REAL_BRIDGE=str(bridge), TEXEED_UNLOCK_GATE=str(gate),
               TEXEED_UNLOCK_QUEUE_BOOK=str(store), TEXEED_UNLOCK_QUEUE_EXPECTATION=expectation)
    result = subprocess.run([probe, project, gate, "measure"], env=env, capture_output=True, text=True, timeout=18)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    conversation = json.loads(store.read_text())["Conversations"][0]
    queue = conversation[shared["QUEUE_KEY"]]
    assert queue["Paused"] == (expectation != "ordinary") and len(queue["Items"]) == 2
    assert conversation["Draft"] == "保留原稿"
    return json.loads(result.stdout)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ("baseline-probe", "candidate-probe", "baseline-bridge", "candidate-bridge", "cached-formula", "output"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--pairs", default=7, type=int)
    parser.add_argument("--diagnose-notice", action="store_true",
                        help="Compare an existing pause to a new pause using the same candidate binaries")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("at least one pair is required")
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(mkdtemp(dir=args.output.resolve(), prefix="appkit-queue-measure-"))
    wrapper = out / "bridge-gate"
    wrapper.write_bytes((HERE / "gate.py").read_bytes())
    wrapper.chmod(0o700)
    print("Evidence:", out, flush=True)
    if args.diagnose_notice:
        baseline = "candidate with existing pause"
        first = ("baseline", args.candidate_probe, args.candidate_bridge, "already-paused")
    else:
        baseline = "47fea66"
        first = ("baseline", args.baseline_probe, args.baseline_bridge, "ordinary")
    variants = [first, ("candidate", args.candidate_probe, args.candidate_bridge, "paused")]
    samples = []
    for pair in range(args.pairs + 1):
        for name, probe, bridge, expectation in variants if pair % 2 == 0 else variants[::-1]:
            sample = trial(probe, bridge, out / f"run-{pair}-{name}", wrapper, args.cached_formula, expectation)
            if pair:
                samples.append(dict(pair=pair, variant=name, **sample))
    metrics = ("pressMilliseconds", "savedMilliseconds", "settledMilliseconds", "heapDeltaBytes", "visibleControls")
    deltas = {
        metric: median(next(row[metric] for row in samples if row["variant"] == "candidate" and row["pair"] == pair) -
                       next(row[metric] for row in samples if row["variant"] == "baseline" and row["pair"] == pair)
                       for pair in range(1, args.pairs + 1))
        for metric in metrics
    }
    (out / "native-performance.json").write_text(json.dumps(dict(baseline=baseline, deltas=deltas, samples=samples),
                                                            indent=2, ensure_ascii=False) + "\n")
    print(deltas, flush=True)


if __name__ == "__main__":
    main()
