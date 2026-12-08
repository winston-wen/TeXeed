#!/usr/bin/env python3
"""Record native cross-conversation inline branch layout and activation."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import shutil
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
common = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
ROOT, SOURCE, STAMP, build = (common[k] for k in ("ROOT", "SOURCE", "STAMP", "build"))
KUMA = json.loads((ROOT / "tests/performance-baselines/macos-ai-cross-branch-link-20261207/kuma.json").read_bytes())


def compile_probe(run, root, name):
    executable = build(run, root, name, HERE / "Probe.swift")
    assets = executable.parents[1] / "Resources/Assets"
    for font in ("Noto-COLRv1.ttf", "TeXeedTwemojiVector.ttf"):
        shutil.copy2(ROOT / "prototypes/ai-chat-v02/fonts" / font, assets / "Fonts")
    (assets / "Emoji").mkdir()
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Emoji/index.json", assets / "Emoji")
    return executable


def fixture(folder, kind, variant):
    project, core, home = (folder / name for name in ("project", "core", "home"))
    project.mkdir(parents=True)
    home.mkdir()
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    if kind == "formula":
        tex = " + ".join("a_{" + str(i) + "}" for i in range(1, 26)) + r"\label{wide-origin}"
        quote = "$$\n" + tex + "\n$$"
        before = "\n\n".join(f"前文第{n}段。这里核对计算条件。" for n in range(1, 14))
        after = "\n\n".join(f"后文第{n}段。这里核对计算结论。" for n in range(1, 15))
        turns = []
        for i in range(1, 24):
            answer = "\n\n".join((before, quote, after)) if i == 12 else f"本轮简答 {i}。"
            turns.append(dict(Id=f"turn-{i}", Question=f"第 {i} 轮测试", Answer=answer, SentAt=STAMP, AnsweredAt=STAMP,
                              Segments=[dict(Id=f"body-{i}", Kind="final", Text=answer, CreatedAt=STAMP)]))
        book = dict(ActiveConversationId="parent", Conversations=[dict(Id="parent", Title="公式回源",
                    Draft="保留父会话未发送草稿", UpdatedAt=STAMP, Turns=turns)])
        notebook.write_text(json.dumps(book, ensure_ascii=False))
        return project, core, home, notebook, quote
    source_fixture = KUMA["sources"]["paragraph" if kind == "prose" else kind]
    quote = source_fixture["selection"]
    title = source_fixture[variant + "Title"]
    prefix = "\n\n".join(f"上文{i}。请核对这一段的已知条件，逐项比较定义、来源和推导，读到容易混淆的符号时再回看当前小节。后面的文字提供与前文一致的上下文。" for i in range(1, 11))
    answer = prefix + "\n\n" + source_fixture["markdown"] + "\n\n" + "\n\n".join(f"原会话的第 {i} 段。" for i in range(1, 25))
    def turn(key, question, content):
        return dict(Id=key, Question=question, Prompt=question, Answer=content, CreatedAt=STAMP,
                    SentAt=STAMP, AnsweredAt=STAMP, FutureTurn={"key": key},
                    Segments=[dict(Id=key + "-body", Kind="final", Text=content, CreatedAt=STAMP)])
    source = turn("source", "验证行内追问", answer)
    anchor = dict(TurnId="source", SegmentId="source-body", Quote=quote, Offset=answer.index(quote),
                  Length=len(quote), Revision="original")
    book = dict(ActiveConversationId="parent", FutureNotebook={"keep": 7}, Conversations=[
        dict(Id="parent", Title="合成源会话", Draft="保留父会话未发送草稿", UpdatedAt=STAMP, Turns=[source]),
        dict(Id="child", Title=title, Draft="保留子会话未发送草稿", UpdatedAt=STAMP,
             ParentConversationId="parent", BranchAnchor=anchor, Turns=[]),
    ])
    notebook.write_text(json.dumps(book, ensure_ascii=False))
    return project, core, home, notebook, quote


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--formula", action="store_true", help="Branch and return twice from one wide formula in the actual workspace")
    parser.add_argument("--variant", choices=("medium", "long", "both"), default="both")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="cross-link-"))
    print("Evidence:", run, flush=True)

    def trial(executable, edition, width, kind, color, iteration, variant):
        project, core, home, notebook, quote = fixture(run / f"{edition}-{width}-{kind}-{color}-{variant}-{iteration}", kind, variant)
        env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        command = [executable, "--probe", project, str(width), kind, color, quote, str(iteration)]
        if edition == "before":
            command.append("--baseline")
        result = subprocess.run(command,
                                env=env, capture_output=True, text=True, timeout=28)
        (project.parent / "native.log").write_text(result.stderr)
        if result.returncode:
            raise RuntimeError(result.stderr)
        saved = json.loads(notebook.read_text())
        observed = json.loads(result.stdout.splitlines()[-1])
        (project.parent / "native.json").write_text(json.dumps(observed, ensure_ascii=False, indent=2) + "\n")
        if kind == "formula":
            parent, *children = saved["Conversations"]
            assert parent["Draft"] == "保留父会话未发送草稿"
            expected = "$$" + quote[3:-3] + r"\tag{1}$$"
            assert len(children) == 2 and all(c["ParentConversationId"] == "parent" and
                       c["BranchAnchor"]["Quote"] == expected for c in children)
            return observed
        assert saved["FutureNotebook"]["keep"] == 7
        assert [c["Draft"] for c in saved["Conversations"]] == ["保留父会话未发送草稿", "保留子会话未发送草稿"]
        assert saved["Conversations"][1]["BranchAnchor"]["Quote"] == quote
        if observed["actualButtonSize"]:
            expected = KUMA[f"{'paragraph' if kind == 'prose' else kind}/{width}"][variant]["box"][2:]
            size = observed["actualButtonSize"]
            if expected[1] < 24:
                assert all(abs(a-b) < 0.05 for a, b in zip(size, expected)), (observed, expected)
            else:
                # The edge rail leaves up to 22 more points for a wrapped label.
                limit = min(width - 119, expected[0] + 22) if kind == "table" else width - 119
                assert expected[0] - 0.05 <= size[0] <= limit + 0.05, (observed, expected)
                assert abs(size[1] - 23.4 * len(observed["titleLineAdvances"])) < 0.05 and size[1] <= expected[1] + 0.05, observed
        return observed

    def baseline_probe():
        if args.baseline_probe:
            return args.baseline_probe
        snapshot = run / "snapshot"
        snapshot.mkdir()
        subprocess.run(["tar", "xf", "-", "-C", snapshot], check=True,
                       input=subprocess.check_output(["git", "archive", args.baseline, str(SOURCE)], cwd=ROOT))
        return compile_probe(run, snapshot / SOURCE, "before")

    candidate = args.probe or compile_probe(run, ROOT / SOURCE, "candidate")
    if args.formula:
        warmup = {"candidate": trial(candidate, "candidate", 780, "formula", "dark", "warmup", "long")}
        pairs = []
        if args.baseline:
            previous = baseline_probe()
            warmup["before"] = trial(previous, "before", 780, "formula", "dark", "warmup", "long")
            for n in range(args.pairs):
                versions = [("before", previous), ("candidate", candidate)]
                if n % 2:
                    versions.reverse()
                pairs.append({name: trial(executable, name, 780, "formula", "dark", n, "long") for name, executable in versions})
                print("formula pair", n + 1, flush=True)
        (run / "report.json").write_text(json.dumps({"baseline": args.baseline, "warmup": warmup, "pairs": pairs},
                                                      ensure_ascii=False, indent=2) + "\n")
        return
    data = {"verification": {}}
    for width in (876, 450):
        for kind in ("prose", "table"):
            for theme in ("dark", "light"):
                for variant in ("medium", "long") if args.variant == "both" else (args.variant,):
                    label = f"{width}-{kind}-{theme}-{variant}"
                    data["verification"][label] = trial(candidate, "candidate", width, kind, theme, "verify", variant)
                    print("PASS", label, flush=True)
    if args.baseline:
        previous = baseline_probe()
        pairs = []
        for n in range(args.pairs + 1):
            versions = list(zip(["before", "candidate"], [previous, candidate]))
            if n % 2:
                versions.reverse()
            pair = {name: {kind: trial(executable, name, 876, kind, "dark", n, "long")
                           for kind in ("prose", "table")} for name, executable in versions}
            if n:
                pairs.append(pair)
            print("pair", n, flush=True)
        data["pairs"] = pairs
        data["pairedMedianDelta"] = {kind: {key: statistics.median(p["candidate"][kind][key] - p["before"][kind][key]
                                                                for p in pairs)
                                           for key in ("dispatchMs", "settledMs", "netHeapBytes", "visibleControls",
                                                       "returnDispatchMs", "returnSettledMs", "returnNetHeapBytes")}
                                    for kind in ("prose", "table")}
    (run / "report.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
