#!/usr/bin/env python3
"""Exercise the original bookmark workflow in a hidden AppKit window."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import re
import subprocess
import tarfile
import tempfile
import zlib

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
APP = ROOT / "src/TeXeed.Mac/Sources/TeXeedMac"
QUESTION = "首问标记甲 和 首行标记乙。\n\n第二问行标记。"
ANSWER = "# 可折叠章节\n\n回答标记甲 和 回答标记乙。\n\n$$a+b$$\n\n| 项目 | 内容 |\n| --- | --- |\n| 甲 | 表格标记 |\n\n# 末节\n\n末节标记。"
ITEMS = [("Zulu", "首问标记甲"), ("B 书签", "首行标记乙"), ("第2问", "第二问行标记"),
         ("Gamma", "回答标记甲"), ("Alpha", "回答标记乙"), ("公式", "$$a+b$$"),
         ("表格", "表格标记"), ("末节", "末节标记")]


def build(directory, source):
    directory.mkdir()
    delegate = directory / "AppDelegate.swift"
    contents = (source / delegate.name).read_text().replace("@main struct TeXeedMain", "struct TeXeedMain")
    delegate.write_text(contents)
    probe = directory / "Probe.swift"
    probe.write_bytes((HERE / "Probe.swift").read_bytes())
    binary = directory / "probe"
    with (directory / "build.log").open("w") as log:
        subprocess.run(["swiftc", "-O", "-j", "4", "-swift-version", "5", "-parse-as-library",
                        *[p for p in sorted(source.glob("*.swift")) if p.name != delegate.name],
                        delegate, probe, "-o", binary],
                       check=True, timeout=240, stdout=log, stderr=log)
    return binary


def fixture(directory):
    project, home = directory / "project", directory / "home"
    project.mkdir(parents=True)
    records = home / "ai/projects"
    records.mkdir(parents=True)
    key = sha256(str(project).upper().encode()).hexdigest().upper()
    draft = "保留主输入草稿"
    stamp = "2026-12-06T01:00:00Z"
    tail = "\n\n".join(f"尾段 {i:02d}." for i in range(1, 31))

    def turn(id, question, answer):
        return dict(Id=id, Prompt=question, Question=question, Answer=answer,
                    SentAt=stamp, AnsweredAt=stamp, CreatedAt=stamp, Incomplete=False,
                    Segments=[dict(Id=f"{id}-answer", Kind="final", Text=answer, CreatedAt=stamp)])

    old = []
    for i, (label, quote) in enumerate(ITEMS):
        if i == 1:
            label = os.getenv("BOOKMARK_LONG", label)
        is_question = i < 3
        source = QUESTION if is_question else ANSWER
        start = source.index(quote)
        original_quote = r"$$a+b\tag{1}$$" if label == "公式" else quote
        old.append(dict(Id=f"bookmark-{i}", Label=label,
                        Anchor=dict(TurnId="source", SegmentId="@question:0" if is_question else "source-answer",
                                    Offset=start, Length=len(quote), Quote=original_quote, TextOffset=start,
                                    Revision=sha256(source.encode()).hexdigest().upper())))
    conversation = dict(Id="root", Title="书签位置对照", Permission=2, Draft=draft,
                        Turns=[turn("source", QUESTION, ANSWER), turn("tail", "补充", tail)],
                        Bookmarks=old, BookmarkBallX=0.98, BookmarkBallY=0.45, FutureSentinel={"receipt":"keep"})
    (records / (key + ".json")).write_text(json.dumps(dict(ActiveConversationId="root", Conversations=[conversation]),
                                                      ensure_ascii=False))
    user = directory / "user"
    user.mkdir()
    faces = Path("Library/Application Support/TeXeed/Fonts/WindowsUI")
    if (Path.home() / faces).is_dir():
        (user / faces).parent.mkdir(parents=True, exist_ok=True)
        (user / faces).symlink_to(Path.home() / faces, target_is_directory=True)
    return project, user, home, records / (key + ".json")


def pdf_commands(pdf):
    for start in re.finditer(rb"\bstream\r?\n", pdf):
        try:
            commands = zlib.decompress(pdf[start.end():]).split()
        except zlib.error:
            continue
        if b" Tm " in b" ".join(commands):
            yield b" ".join(commands)


def exercise(directory, binary, bridge, baseline, keyboard_parity=False, legacy=False):
    project, user, home, path = fixture(directory)
    environment = dict(os.environ, TEXEED_MAC_BRIDGE=str(bridge), TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(user))
    flags = ["--baseline"] if baseline else []
    if legacy:
        flags.append("--legacy-shelf")
    if keyboard_parity:
        flags.append("--keyboard-parity")
    proc = subprocess.run([binary, project, *flags], capture_output=True, text=True, timeout=60, env=environment)
    (directory / "appkit.log").write_text(proc.stdout + proc.stderr)
    if proc.returncode:
        raise RuntimeError(proc.stdout + proc.stderr)
    value = json.loads(proc.stdout.splitlines()[-1])
    if keyboard_parity:
        def close(actual, expected):
            assert len(actual) == len(expected) and all(abs(a - b) < .001 for a, b in zip(actual, expected)), actual

        close(value["geometry"]["heading"], [13, 13, 334, 19.95])
        close(value["geometry"]["query"], [13, 40.95, 334, 30.25])
        close(value["geometry"]["order"], [227, 87.2, 120, 21.96])
        close(value["geometry"]["clip"], [14, 114.16, 318, 116])
        close(value["geometry"]["row0"], [14, 114.16, 318, 39.29])
        close(value["geometry"]["row1"], [14, 153.45, 318, 39.29])
        close([item[1] for item in value["pages"]], [0, 0, 78.58, 157.16, 157.16])
        close(value["hint"], [22, 48.095, 321, 15.96])
        close(value["empty"], [13, 119.16, 334, 15.96])
        close(value["emptyPanel"][2:], [360, 148.12])
        close(value["text"], [11, 19.547, 16.25])
        assert value["hintHidden"] and value["selectedAfterReopen"] == 3
        assert value["completion"] == [5, 0]
        if environment.get("BOOKMARK_CAPTURE"):
            assert value["home"] == [0, 0] and value["end"] == [131, 546], value["end"]
            assert value["paste"] == "a首行d" and value["pasteSelection"] == [1, 2]
            close(value["rail"], [332, 114.16, 14, 116])
            close([value["thumb"]], [.25])
            close(value["wheel"], [117.87, 43.5, 29])
            for row, offset in (("firstRow", 0), ("secondRow", 39.29), ("fifthRow", 0), ("wheelRow", 0)):
                boxes = value[row]
                close(boxes["row"], [14, 114.16 + offset, 318, 39.29])
                close(boxes["label"][:2], [26, 125.16 + offset])
                close([boxes["label"][3]], [17.29])
                close([boxes["remove"][1], boxes["remove"][3]], [122.16 + offset, 23.29])
                # Segoe UI may be absent. Keep its measured advance plus both five-point insets.
                x, _, width, _ = boxes["remove"]
                close([x + width, boxes["label"][2] + 26 + 5], [319, x])
            for label in ("heading", "hint", "empty", "query", "active", "inactive", "hover", "order-option"):
                pdf = (Path(environment["BOOKMARK_CAPTURE"]) / (label + ".pdf")).read_bytes()
                assert b"/Font" in pdf and b"/Subtype /Image" not in pdf, label
                commands = b" ".join(pdf_commands(pdf))
                if label == "order-option":
                    # Bottom-up PDF origin, 25.96 - 8.01 = 17.95 from row top.
                    assert b"8 8.01 cm BT 12" in commands
                    if environment.get("BOOKMARK_THEME") != "light":
                        assert b"0.9764706 0.8 0.4235294 sc" in commands
                if label == "query":
                    # Check the painted clip independently of the logical control bounds.
                    assert b"9 7 316 16.25 re W" in commands
                if label in ("active", "hover"):
                    assert b"0.1490196 0.6274510 0.8549020 sc" in commands
                if label == "inactive":
                    assert b"0.8549020 0.8549020 0.8549020 sc" in commands
                if label == "hover":
                    light = environment.get("BOOKMARK_THEME") == "light"
                    fill = b"0.8666667 0.9568627 1 sc" if light else b"0.2941176 0.2588235 0.2588235 sc"
                    assert fill in commands
    saved = json.loads(path.read_text())["Conversations"][0]
    assert saved["Draft"] == "保留主输入草稿" and len(saved["Turns"]) == 2
    assert saved["FutureSentinel"] == {"receipt": "keep"}
    if not baseline:
        assert saved["BookmarkSort"] == "alphabetical"
        assert legacy or (saved["BookmarkBallX"], saved["BookmarkBallY"]) == (0.98, 0.45)
        assert {b["Id"] for b in saved["Bookmarks"]} == {f"bookmark-{i}" for i in range(8) if i != 4}

        def call(command, **fields):
            request = dict(command=command, root=str(project), **fields)
            raw = subprocess.run([bridge], input=json.dumps(request), capture_output=True, text=True,
                                 check=True, env=environment, timeout=20)
            response = json.loads(raw.stdout.splitlines()[-1])
            assert response["ok"], response
            return response["result"]

        formula = "$$a+b$$"
        segment = call("aiNotebook")["conversations"][0]["turns"][0]["segments"][0]
        result = call("aiBookmarkAdd", conversationId="root", text="公式副本",
                      answerSelection=dict(turnId="source", segmentId=segment["id"], offset=segment["text"].index(formula),
                                           length=len(formula), revision=segment["revision"], quote=formula))
        added = result["conversations"][0]["bookmarks"][-1]["anchor"]
        assert added["quote"] == r"$$a+b\tag{1}$$" and added["previewKind"] == "formula", added
        value["newFormulaQuote"] = added["quote"]
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--source-dir", type=Path, default=APP)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-bookmark-shelf")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline", action="store_true")
    parser.add_argument("--keyboard-parity", action="store_true")
    parser.add_argument("--compare", metavar="REVISION")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--baseline-has-shelf", action="store_true")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="bookmarks-", dir=args.output.resolve()))
    print(f"Evidence: {run}", flush=True)
    binary = args.binary or build(run / "compiled", args.source_dir)
    if args.compare:
        if not args.baseline_bridge:
            parser.error("--baseline-bridge is required with --compare")
        before = args.baseline_binary
        if before is None:
            relative = APP.relative_to(ROOT)
            archive = run / "baseline.tar"
            with archive.open("wb") as stream:
                subprocess.run(mac_history.archive(args.compare, str(relative)), cwd=ROOT, stdout=stream, check=True)
            baseline_sources = run / "baseline-source"
            baseline_sources.mkdir()
            with tarfile.open(archive) as files:
                files.extractall(baseline_sources, filter="data")
            before = build(run / "compiled-before", baseline_sources / relative)
        variants = [("baseline", before.resolve(), args.baseline_bridge.resolve(), not args.baseline_has_shelf, args.keyboard_parity and args.baseline_has_shelf),
                    ("candidate", binary.resolve(), args.bridge.resolve(), False, args.keyboard_parity)]
        samples = []
        for index in range(args.pairs + 1):
            pair = {}
            for label, probe, bridge, baseline, keyboard_parity in variants if index % 2 == 0 else reversed(variants):
                pair[label] = exercise(run / f"{label}-{index}", probe, bridge, baseline, keyboard_parity, label == "baseline")
            if index:
                samples.append(pair)
        (run / "paired.json").write_text(json.dumps(dict(baseline=args.compare, warmupPairs=1, pairs=samples),
                                                   ensure_ascii=False, indent=2) + "\n")
        print("PASS bookmark list workflow and paired native measurements", flush=True)
        return
    print(json.dumps(exercise(run / "sample", binary.resolve(), args.bridge.resolve(), args.baseline, args.keyboard_parity),
                     ensure_ascii=False))


if __name__ == "__main__":
    main()
