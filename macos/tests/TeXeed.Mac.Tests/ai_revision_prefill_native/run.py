#!/usr/bin/env python3
"""Exercise the actual reply context buttons and persisted composer draft."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
base = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
ROOT, SOURCE, STAMP, build = (base[key] for key in ("ROOT", "SOURCE", "STAMP", "build"))
BODY = "保留这行未发送的草稿。\n下一行连同 Unicode 🗨️ 保留。"
DRAFTS = {"plain": BODY, "empty": "", "retarget": "请改写第 9 轮：" + BODY, "same": "请改写第 2 轮：" + BODY}


def fixture(work, draft):
    project, core = work / "project", work / "core"
    project.mkdir(parents=True)
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    rows = []
    for n, answer in enumerate(("第一轮答复正文。", "第二轮答复正文。", "第三轮已中止。"), 1):
        turn = dict(Id=f"turn-{n}", Question=f"问题 {n}。", Prompt=f"问题 {n}。", Answer=answer, CreatedAt=STAMP,
                    SentAt=STAMP, EndedAt=STAMP, Incomplete=n == 3,
                    Segments=[dict(Id=f"answer-{n}", Kind="final", Text=answer, CreatedAt=STAMP)], Future={"n": n})
        if n == 3:
            turn["EndReason"] = "user"
        else:
            turn["AnsweredAt"] = STAMP
        rows.append(turn)
    document = dict(ActiveConversationId="prefill-fixture", FutureBook="keep", Conversations=[
        dict(Id="prefill-fixture", Title="改稿入口", Draft=draft, Permission=0, Turns=rows)])
    notebook.write_text(json.dumps(document, ensure_ascii=False))
    return notebook, project, core, document


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--undo", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    scratch = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="revision-"))
    print(scratch, flush=True)
    program = args.probe or build(scratch, ROOT / SOURCE, "candidate", HERE / "Probe.swift")
    seq = 0

    def trial(binary, edition, menu, draft, measure=False):
        nonlocal seq
        seq += 1
        book, project, core, original = fixture(scratch / f"trial-{seq:02}", DRAFTS[draft])
        env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(core), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        cmd = [binary, project, edition, menu] + (["--measure"] if measure else ["--undo"] if args.undo and draft in ("plain", "retarget") else [])
        tested = subprocess.run(cmd, env=env, text=True, capture_output=True, timeout=20)
        (project.parent / "stderr.txt").write_text(tested.stderr)
        if tested.returncode:
            raise RuntimeError(tested.stderr)
        data = json.loads(tested.stdout.strip().splitlines()[-1])
        saved = json.loads(book.read_text())
        assert saved["FutureBook"] == "keep"
        assert saved["Conversations"][0]["Draft"] == data["endingDraft"]
        assert len(saved["Conversations"][0]["Turns"]) == 3
        # Native serialization may emit omitted fields; compare authority-bearing
        # content and unknown properties, not an incidental JSON representation.
        for a, b in zip(saved["Conversations"][0]["Turns"], original["Conversations"][0]["Turns"]):
            for key in ("Id", "Answer", "Future", "Prompt", "Segments"):
                assert a[key] == b[key] if key != "Segments" else a[key][0]["Text"] == b[key][0]["Text"]
        return data

    verify = {f"{menu}-{kind}": trial(program, "candidate", menu, kind) for menu in ("footer", "body") for kind in DRAFTS}
    report = {"verification": verify}
    print("PASS draft replacement, caret, real menu focus, synthetic session and safe storage", flush=True)
    if args.baseline:
        archive = scratch / "archive"
        archive.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", archive], input=subprocess.check_output(
            mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT), check=True)
        baseline = build(scratch, archive / SOURCE, "before", HERE / "Probe.swift")
        pairs = []
        for i in range(args.pairs + 1):
            order = [("before", baseline), ("candidate", program)]
            pair = {key: trial(bin, key, "footer", "retarget", True) for key, bin in (order if i % 2 == 0 else reversed(order))}
            if i:
                pairs.append(pair)
            print(f"Pair {i}", flush=True)
        metrics = ("dispatchMs", "adjustedMs", "netHeapBytes", "visibleControls")
        delta = {m: statistics.median(row["candidate"][m] - row["before"][m] for row in pairs) for m in metrics}
        report.update(baseline=args.baseline, pairs=pairs, pairedMedianDelta=delta)
        print(json.dumps(delta))
    (scratch / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    run()
