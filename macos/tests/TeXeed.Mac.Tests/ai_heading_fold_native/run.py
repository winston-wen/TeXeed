#!/usr/bin/env python3
"""Compare persisted WPF heading keys with AppKit source navigation and fold geometry."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import plistlib
import shutil
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T02:00:00Z"


def seed(project, store, call):
    preface = "公式 $x^2$ 在标题之前。\r\n\r\n" + "前置段落用于确保能够滚动阅读。\r\n\r\n" * 18
    first = (preface + "# 独立标题\r\n\r\n隐藏独立正文\r\n\r\n"
             "# 父标题\r\n\r\n父标题引言\r\n\r\n"
             "## 兄弟标题\r\n\r\n隐藏兄弟正文\r\n\r\n"
             "## 下级标题\r\n\r\n下级引言\r\n\r\n"
             "### 目标标题\r\n\r\n隐藏目标正文\r\n\r\n"
             "# 收尾标题\r\n\r\n收尾不受影响\r\n\r\n" + "末尾段落用于确保能够居中。\r\n\r\n" * 28)
    second = "## 下一轮标题\n\n隐藏下一轮正文\n\n"
    turns = [
        turn("turn-a", first),
        turn("turn-b", second, collapsed=True),
    ]
    book = {"ActiveConversationId": "root", "FutureBook": {"preserve": True}, "Conversations": [
        {"Id": "root", "Title": "标题原生夹具", "Draft": "保留现有草稿", "Permission": 0, "Turns": turns}]}
    store.write_text(json.dumps(book, ensure_ascii=False))
    opened = call({"command": "aiNotebook", "root": str(project), "conversationId": "root",
                   "preserveActiveConversation": True})
    assert opened["ok"], opened
    presentation = [t["segments"][0]["presentation"] for t in opened["result"]["conversations"][0]["turns"]]
    headings = presentation[0]["headings"]
    assert [h["level"] for h in headings] == [1, 1, 2, 2, 3, 1], headings
    assert [first[h["titleStart"]:h["titleStart"]+h["titleLength"]] for h in headings] == [
        "独立标题", "父标题", "兄弟标题", "下级标题", "目标标题", "收尾标题"]
    placeholder = "TEXEED" + "a" * 32 + "M0END"
    old_first_key = "seg-turn-a:" + str(first.index("# 独立标题") + len(placeholder) - len("$x^2$"))
    assert headings[0]["key"] == old_first_key, (headings[0], old_first_key)
    saved_keys = [h["key"] for h in headings[:-1]]
    turns[0]["CollapsedSections"] = {key: True for key in saved_keys}
    turns[0]["CollapsedSections"]["future-segment:999"] = True
    turns[1]["CollapsedSections"] = {presentation[1]["headings"][0]["key"]: True}
    store.write_text(json.dumps(book, ensure_ascii=False))
    (project / "headings.json").write_text(json.dumps(saved_keys, ensure_ascii=False))
    print("PASS bridge WPF keys after TeX placeholders, UTF-16 original title spans, and heading levels", flush=True)


def turn(identity, answer, collapsed=False):
    return {"Id": identity, "Question": f"Question {identity}", "Answer": answer, "CreatedAt": STAMP,
            "SentAt": STAMP, "AnsweredAt": STAMP, "Collapsed": collapsed, "FutureField": identity,
            "Segments": [{"Id": f"seg-{identity}", "Kind": "final", "Text": answer, "CreatedAt": STAMP}]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/heading/native", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--mixed", action="store_true", help="Use the KUMA mixed heading fixture")
    parser.add_argument("--parity", action="store_true", help="Assert measured KUMA geometry and focused objects")
    parser.add_argument("--baseline", help="Git ref for interleaved --mixed samples")
    parser.add_argument("--probe", type=Path, help="Reuse a probe compiled by this runner")
    parser.add_argument("--width", type=int, choices=(876, 520), default=876)
    parser.add_argument("--light", action="store_true")
    args = parser.parse_args()
    if args.baseline and not (args.mixed and args.measure and args.parity):
        parser.error("--baseline requires --mixed --measure N --parity")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    project = run / "HeadingProject"
    project.mkdir()
    core = run / "core"
    path = core / "ai/projects"
    path.mkdir(parents=True)
    home = run / "home"
    home.mkdir()
    store = path / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    bridge = args.bridge.resolve()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home),
               TEXEED_HEADING_PARITY="1" if args.parity else "0",
               TEXEED_HEADING_WIDTH=str(args.width), TEXEED_HEADING_LIGHT="1" if args.light else "0")

    def call(request):
        result = subprocess.run([bridge], input=json.dumps(request), text=True, env=env,
                                capture_output=True, timeout=20)
        return json.loads(result.stdout)

    if args.mixed:
        answer = ("# 主标题 $x^2$ 接公式\n\n正文公式 $a+b$ 再看 \\eqref{mark}\n\n"
                  "## 子标题 $y_1$ 子段\n\n二级说明\n\n"
                  "$$\na+b\\label{mark}\n$$\n\n"
                  "# 文末标题\n\n" + "末尾段落用于确保能够居中。\n\n" * 18)
        previous = [turn(f"prior-{i}", "Earlier answer.", collapsed=True) for i in range(1, 7)]
        book = {"ActiveConversationId": "root", "Conversations": [
            {"Id": "root", "Draft": "保留现有草稿", "Turns": [*previous, turn("mixed", answer), turn("next", "下一轮说明")]}]}
        store.write_text(json.dumps(book, ensure_ascii=False))
    else:
        seed(project, store, call)
    def compile_probe(source_root, tag):
        sources = run / tag / "sources"
        shutil.copytree(source_root, sources)
        delegate = sources / "AppDelegate.swift"
        delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
        probe = run / tag / "TeXeedHeadingProbe.app/Contents/MacOS/TeXeedHeadingProbe"
        probe.parent.mkdir(parents=True)
        fonts = probe.parent.parent / "Resources/Assets/Fonts"
        fonts.mkdir(parents=True)
        shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
        (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "org.texeed.AIHeadingProbe", "CFBundleExecutable": probe.name,
            "CFBundlePackageType": "APPL",
        }))
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                        *map(str, sorted(sources.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)], check=True)
        return probe

    probe = args.probe.resolve() if args.probe else compile_probe(args.sources, "candidate")
    if args.baseline:
        compare = run / "historical"
        compare.mkdir()
        relative = Path("src/TeXeed.Mac/Sources/TeXeedMac")
        archived = subprocess.check_output(mac_history.archive(args.baseline, str(relative)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", compare], input=archived, check=True)
        ref = compile_probe(compare / relative, "baseline")
        original = store.read_bytes()
        pairs = []
        for repeat in range(args.measure + 1):
            pair = {}
            ordering = (("before", ref), ("candidate", probe))
            for label, app in ordering if repeat % 2 == 0 else reversed(ordering):
                store.write_bytes(original)
                sample = subprocess.run([app, "--mixed", project], text=True, stdout=subprocess.PIPE,
                                        env=dict(env, TEXEED_HEADING_PARITY="0" if label == "before" else "1"),
                                        check=True, timeout=40)
                rows = [json.loads(line) for line in sample.stdout.splitlines() if line.startswith("{")]
                assert len(rows) == 2, sample.stdout
                pair[label] = dict(rows[0], **rows[1])
            if repeat > 0:
                pairs.append(pair)
            print("Pair", repeat, flush=True)
        metrics = ("loadedMilliseconds", "clickPairMs", "dispatchMs", "settledMs", "netHeapBytes", "visibleControls", "visibleViews")
        report = {"historical": args.baseline, "width": args.width, "light": args.light,
                  "median": {key: {m: statistics.median(p[key][m] for p in pairs) for m in metrics}
                             for key in ("before", "candidate")},
                  "pairedMedianDelta": {m: statistics.median(p["candidate"][m] - p["before"][m] for p in pairs)
                                        for m in metrics},
                  "pairs": pairs}
        (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps(report["pairedMedianDelta"], ensure_ascii=False))
        return
    phases = (["--mixed"] * max(1, args.measure + 1) if args.mixed else
              ["--measure"] * (args.measure + 1) if args.measure else ["--test", "--reopen"])
    original = store.read_bytes() if args.mixed else None
    for phase in phases:
        if original is not None:
            store.write_bytes(original)
        subprocess.run([probe, phase, project], env=env, check=True, timeout=40)
    if args.measure or args.mixed:
        return
    book = json.loads(store.read_text())
    first, second = book["Conversations"][0]["Turns"]
    keys = json.loads((project / "headings.json").read_text())
    assert book["FutureBook"]["preserve"] and first["FutureField"] == "turn-a"
    assert first["CollapsedSections"] == dict(zip(keys, (True, False, True, False, True))) | {"future-segment:999": True}
    assert not second["Collapsed"] and list(second["CollapsedSections"].values()) == [True]
    existing = call({"command": "aiNotebook", "root": str(project), "conversationId": "root",
                     "preserveActiveConversation": True})
    revision = existing["result"]["conversations"][0]["turns"][0]["segments"][0]["revision"]
    before = store.read_bytes()
    rejected = call({"command": "aiHeadingFold", "root": str(project), "conversationId": "root", "headingFolds": [
        {"turnId": "turn-a", "key": keys[0], "revision": revision, "before": True, "after": False},
        {"turnId": "turn-a", "key": keys[1], "revision": revision, "before": True, "after": True},
    ]})
    assert not rejected["ok"] and store.read_bytes() == before, rejected
    print("PASS exact stored ancestors, sibling, old keys, and atomic conflict")
    review = call({"command": "aiRevision", "root": str(project), "conversationId": "root", "turnId": "turn-a"})
    assert review["ok"], review
    baseline = review["result"]
    row = next(row for row in baseline["rows"] if row["text"].startswith("公式"))
    parts = [{"kind": "text", "value": "整理时新增一句前文。" + row["text"]}]
    parts.extend(part for part in row["parts"] if part["kind"] == "keep")
    saved = call({"command": "aiRevisionCommit", "root": str(project), "conversationId": "root", "turnId": "turn-a",
                  "revisionVersion": baseline["version"], "revisionChanges": [
                      {"row": row["id"], "position": "replace", "paragraphs": [{"level": row["level"], "parts": parts}]}
                  ]})
    assert saved["ok"], saved
    reloaded = call({"command": "aiNotebook", "root": str(project), "conversationId": "root",
                     "preserveActiveConversation": True})
    updated = reloaded["result"]["conversations"][0]["turns"][0]
    segment = updated["segments"][0]
    shifted = [heading["key"] for heading in segment["presentation"]["headings"][:-1]]
    assert len(shifted) == len(keys) and all(old != new for old, new in zip(keys, shifted))
    assert updated["collapsedSections"] == dict(zip(shifted, (True, False, True, False, True))) | {"future-segment:999": True}
    stale = call({"command": "aiHeadingFold", "root": str(project), "conversationId": "root", "headingFolds": [
        {"turnId": "turn-a", "key": shifted[0], "revision": revision, "before": True, "after": False}
    ]})
    assert not stale["ok"] and "标题已改变" in stale["error"], stale
    print("PASS revision row IDs carry fold state to shifted WPF keys, stale writes rejected")


if __name__ == "__main__":
    main()
