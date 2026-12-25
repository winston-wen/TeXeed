#!/usr/bin/env python3
"""Compare WPF's locked-form fixture with a hidden AppKit window and real bridge."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import shutil
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
STAMP = "2026-12-05T02:00:00Z"
LOCK_KEY = "texeedFormLockedV1"
REOPEN_KEY = "texeedFormManualReopenV1"
DRAFT_KEY = "texeedFormDraftV1"
SUBMISSION_KEY = "texeedFormSubmissionsV1"


def digest(text):
    return sha256(text.encode()).hexdigest().upper()


def seed(folder, cached_formula=None, keyboard_fields=False):
    project = folder / "Project"
    project.mkdir(parents=True)
    core = folder / "Core"
    paths = core / "ai/projects"
    paths.mkdir(parents=True)
    store = paths / (digest(str(project).upper()) + ".json")
    before = "\n\n".join(f"前文 {i}：继续阅读。" for i in range(25))
    after = "\n\n".join(f"后文 {i}：还有内容。" for i in range(60))
    block = "$z^2$\n\n| 项 | 答案 |\n|---|---|\n| 一 | {{text:first}} |\n| 二 | {{text:second}} |"
    if keyboard_fields:
        block += "\n\n{{textarea:work}}\n\n{{radio:plan:a:方案甲}} {{radio:plan:b:方案乙}}"
    source = "\n\n".join([before, block, after])

    def turn(id, question, answer):
        return dict(Id=id, Question=question, Prompt=question, Answer=answer, Incomplete=False, CreatedAt=STAMP,
                    SentAt=STAMP, AnsweredAt=STAMP, Segments=[dict(Id=id + "-answer", Kind="final", Text=answer, CreatedAt=STAMP)])

    exercise = turn("source", "练习", source)
    draft = {"text:first": "保留答案", "text:second": ""}
    if keyboard_fields:
        draft["radio:plan"] = "a"
    submission = dict(TurnId="source", Values=draft)
    exercise.update(texeedFormProtocolVersion=1, **{DRAFT_KEY: draft, LOCK_KEY: submission})
    sent = turn("submitted", "先问一个问题", "继续解释。")
    sent.update(texeedFormProtocolVersion=1, **{SUBMISSION_KEY: [submission]})
    turns = [exercise, sent, *(turn(f"later-{i}", "后续问题", "后续回答。") for i in range(12))]
    book = dict(ActiveConversationId="root", Conversations=[
        dict(Id="root", Title="解锁等待夹具", Draft="保留原稿", Turns=turns)
    ])
    store.write_text(json.dumps(book, ensure_ascii=False), encoding="utf-8")
    if cached_formula is not None:
        # The timed path starts with layout ready for both versions.
        cache = core / "ai/math-svg"
        cache.mkdir()
        (cache / (digest("latex-svg-v1\nFalse\nz^2") + ".svg")).write_bytes(cached_formula.read_bytes())
    gate = folder / "Gate"
    gate.mkdir()
    if cached_formula is not None:
        (gate / "release").write_text("success")
    return project, core, store, gate


def compile_probe(source, executable, modern=False):
    frozen = executable.with_suffix(".sources")
    frozen.mkdir()
    files = [Path(shutil.copy2(file, frozen)) for file in sorted(source.glob("*.swift"))
             if file.name not in {"AppDelegate.swift", "main.swift"}]
    probe = shutil.copy2(HERE / "Probe.swift", frozen)
    with executable.with_suffix(".compile.log").open("w") as log:
        subprocess.run(["swiftc", "-swift-version", "5", "-O", "-j", "5", "-parse-as-library",
                        *(["-D", "PRACTICE_UNLOCK_POPUP"] if modern else []), *map(str, files),
                        str(probe), "-o", str(executable)], stdout=log, stderr=log, cwd=ROOT, check=True)


def trial(executable, bridge, folder, mode, wrapper, cached_formula=None):
    project, core, store, gate = seed(folder, cached_formula,
                                      mode.startswith("keyboard-") or mode == "measure-multiline")
    environment = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(wrapper),
                       TEXEED_UNLOCK_REAL_BRIDGE=str(bridge), TEXEED_UNLOCK_GATE=str(gate))
    run = subprocess.run([executable, project, gate, mode], env=environment, capture_output=True, text=True, timeout=25)
    (folder / "probe.log").write_text(run.stdout + run.stderr)
    if run.returncode:
        raise RuntimeError(f"{mode} ({run.returncode}): {run.stdout}{run.stderr}")
    result = json.loads(run.stdout)
    notebook = json.loads(store.read_text())
    conversation = notebook["Conversations"][0]
    assert conversation["Draft"] == "保留原稿"
    turns = conversation["Turns"]
    assert len(turns) == 14 and turns[1][SUBMISSION_KEY][0]["Values"]["text:first"] == "保留答案", turns[:2]
    assert turns[0][DRAFT_KEY]["text:first"] == "保留答案"
    expected = mode in {"success", "baseline", "measure", "measure-multiline", "keyboard-space", "keyboard-enter"}
    assert (turns[0].get(REOPEN_KEY) == "submitted") == expected, turns[0]
    confirmed = gate / "unlocks"
    assert confirmed.exists() == expected
    if expected:
        attempts = 2 if mode == "keyboard-enter" else 1
        assert confirmed.read_text().splitlines() == ["unlock"] * attempts
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline", default="a433aca")
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--cached-formula", type=Path, help="Reuse the actual z^2 SVG from a prior success trial")
    parser.add_argument("--cases", nargs="*", choices=["baseline", "cancel", "fail", "success", "keyboard-space", "keyboard-enter", "send-during-layout"],
                        default=["baseline", "cancel", "fail", "success"], help="Pass with no values to run timing only")
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--measure-multiline", action="store_true", help="Measure the ready multiline source and its prompt")
    args = parser.parse_args()
    if args.pairs < 0 or (not args.cases and not args.pairs):
        parser.error("select functional cases or a positive number of timing pairs")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="practice-unlock-"))
    print("Evidence:", run, flush=True)
    wrapper = run / "bridge-gate"
    wrapper.write_bytes((HERE / "bridge_gate.py").read_bytes())
    wrapper.chmod(0o700)
    baseline = args.baseline_probe
    if baseline is None and ("baseline" in args.cases or args.pairs > 0):
        previous = run / "before"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, SOURCE), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
        baseline = run / "baseline"
        source = previous / SOURCE
        compile_probe(source, baseline, modern=(source / "AIPracticeUnlockPopup.swift").is_file())
    candidate = args.candidate_probe
    if candidate is None and (any(mode != "baseline" for mode in args.cases) or args.pairs > 0):
        candidate = run / "candidate"
        compile_probe(ROOT / SOURCE, candidate, modern=True)

    evidence = [trial(baseline if mode == "baseline" else candidate, args.bridge.resolve(), run / ("case-" + mode), mode, wrapper)
                for mode in args.cases]
    if evidence:
        (run / "functional.json").write_text(json.dumps(evidence, indent=2, ensure_ascii=False) + "\n")
        print(evidence, flush=True)
    if args.pairs:
        mode = "measure-multiline" if args.measure_multiline else "measure"
        cached_formula = args.cached_formula or run / "case-success/Core/ai/math-svg" / (digest("latex-svg-v1\nFalse\nz^2") + ".svg")
        if not cached_formula.is_file():
            parser.error("include the success case or supply its real formula with --cached-formula")
        rows = []
        variants = [("baseline", baseline), ("candidate", candidate)]
        for pair in range(args.pairs + 1):
            order = variants if pair % 2 == 0 else variants[::-1]
            for name, executable in order:
                sample = trial(executable, args.bridge.resolve(), run / f"measure-{pair}-{name}", mode, wrapper, cached_formula)
                if pair:
                    rows.append(dict(pair=pair, variant=name, **sample))
        deltas = {metric: median(next(row[metric] for row in rows if row["pair"] == i and row["variant"] == "candidate") -
                                 next(row[metric] for row in rows if row["pair"] == i and row["variant"] == "baseline")
                                 for i in range(1, args.pairs + 1))
                  for metric in ("pressMilliseconds", "savedMilliseconds", "settledMilliseconds",
                                 "heapDeltaBytes", "visibleControls")}
        (run / "performance.json").write_text(json.dumps(dict(baseline=args.baseline, deltas=deltas, samples=rows), indent=2) + "\n")
        print(deltas, flush=True)


if __name__ == "__main__":
    main()
