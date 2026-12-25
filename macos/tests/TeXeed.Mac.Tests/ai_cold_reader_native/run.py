#!/usr/bin/env python3
"""Run the AppKit cold reader against the Windows AiColdWheelTests conversation."""
import argparse
import re
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

KEY_MODES = ("keys", "select", "long-select", "carets", "modifiers", "wrap", "edges", "clicks", "mixed", "math-lines", "math-wrap", "math-bold", "math-tall", "math-asymmetric", "math-selection", "math-multiline", "code-selection", "code-plain", "code-wrap", "fence-selection", "fence-narrow", "fence-clicks", "fence-keys", "fence-direction", "fence-home")
HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T02:00:00Z"
TABLE = "| 项目 | 测量方法 |\n| --- | --- |\n| 长度 | 读刻度 |\n| 用时 | 读秒表 |"
PARAGRAPH = "先读取本组样本中的数据，分别比较测量前后的数值，并保留每次观测的有效位数。"
FORMULA = r"z^x=\operatorname{Rec}(w',c_x)"


def seed(project, core, with_practice, ordinary=False):
    first_blocks = []
    for section in range(1, 16):
        first_blocks.extend((f"## 测量 {section}", PARAGRAPH * 2, f"$$\n{FORMULA}\n$$",
                             TABLE if section % 5 == 0 else PARAGRAPH))
    first = "\n\n".join(first_blocks)
    rows = []
    offset = 0
    for block in first_blocks:
        heading = block.startswith("## ")
        rows.append({"Id": f"answer/{offset}", "SegmentId": "answer", "Level": 2 if heading else 0,
                     "Locked": block.startswith(("$$", "|")), "Text": block[3:] if heading else block,
                     "Before": "\n\n" if offset else "", "Links": [], "OriginalLevel": 2 if heading else 0})
        offset += len(block) + 2

    def turn(number, question, body, activity=0):
        steps = [{"Id": f"step{index}", "Kind": "activity", "Text": f"已记录第 {index} 次读数", "CreatedAt": STAMP}
                 for index in range(1, activity + 1)]
        return {"Id": f"cold-{number}", "Question": question, "Answer": body, "CreatedAt": STAMP,
                "SentAt": STAMP, "AnsweredAt": STAMP, "Collapsed": number in (2, 3, 4, 5, 7),
                "Segments": steps + [{"Id": "answer", "Kind": "final", "Text": body, "CreatedAt": STAMP}]}

    first_turn = turn(1, "读一遍实验记录。", first)
    if not ordinary:
        first_turn["RevisionHistory"] = [{"Id": "revised", "Author": "user", "At": STAMP,
                                          "Rows": rows, "Sources": {"answer": first}}]
    short = f"{PARAGRAPH}\n\n{TABLE}\n\n{PARAGRAPH}\n\n{{{{radio:method:distance:记录距离}}}}\n\n{{{{radio:method:time:记录时间}}}}"
    turns = [first_turn] + [turn(n, f"第 {n} 组怎样读取？", short, n % 4 + 3) for n in range(2, 12)]
    if with_practice:
        for active_turn in turns[1:]:
            active_turn["texeedFormProtocolVersion"] = 1
    conversation = {"Id": "root", "Title": "冷启动阅读夹具", "Draft": "保留冷启动草稿", "Permission": 0,
                    "ReadingTurnId": turns[-1]["Id"], "Turns": turns}
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps({"ActiveConversationId": "root", "Conversations": [conversation]}, ensure_ascii=False))
    math_cache = core / "ai/math-svg"
    math_cache.mkdir()
    cache_key = sha256(f"latex-svg-v1\nTrue\n{FORMULA}".encode()).hexdigest().upper()
    shutil.copy2(ROOT / "tests/TeXeed.AppTests/Fixtures/eqref/single.svg", math_cache / (cache_key + ".svg"))
    return store


def build(sources, run):
    snapshot = run / "sources"
    shutil.copytree(sources, snapshot)
    # Observe the final vector path at the draw call, including TextKit clipping.
    chrome = snapshot / "AIReadingLinkChrome.swift"
    chrome.write_text(chrome.read_text().replace("        context.addPath(path)",
        "        ProbeSelection.last = path.copy()\n        context.addPath(path)", 1))
    workspace = snapshot / "AIWorkspaceView.swift"
    marker = "                NSBezierPath(roundedRect: background, xRadius: 4, yRadius: 4).fill()"
    workspace.write_text(workspace.read_text().replace(marker,
        "                ProbeSelection.papers.append([background.minX,background.minY,background.width,background.height])\n" + marker, 1))
    delegate = snapshot / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    probe = run / "TeXeedColdReaderProbe.app/Contents/MacOS/TeXeedColdReaderProbe"
    probe.parent.mkdir(parents=True)
    fonts = probe.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    shutil.copy2(ROOT / "prototypes/ai-chat-v02/fonts/CascadiaMono.ttf", fonts)
    (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AIColdReaderProbe", "CFBundleExecutable": probe.name,
        "CFBundlePackageType": "APPL",
    }))
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                    *map(str, sorted(snapshot.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)], check=True)
    return probe


def verify_keys(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-keys-20261214/kuma.json").read_text())
    assert abs(result["height"] - ref["viewport"][1]) < .01
    assert result["extra"] == 0
    tail = result["tail"]
    assert tail[-1][1] == ref["margin"]
    assert abs(tail[-3][0] - ref["footerTop"]) < .26, tail
    assert abs(tail[-2][0] + tail[-2][1] - 1 - ref["dividerTop"]) < .26, tail
    # Convert the TextKit line top to WPF's character-box top.
    assert abs(tail[2][0] + 3.726667 - ref["lastCharacterTop"]) < .26, tail
    trace = iter(result["trace"])
    for focus, initial, steps in [
        ("text", 0, ref["text"]), ("text", 1000, ref["middle"]),
        ("viewport", 1000, ref["viewportKeys"]), ("text", 1000, [ref["rightPage"]]),
        ("viewport", 1000, [ref["gutterPage"]])
    ]:
        start = next(trace)
        assert start["focus"] == focus and abs(start["offset"] - initial) < .01, start
        for expected in steps:
            step = next(trace)
            assert step["focus"] == focus and abs(step["offset"] - expected) < .26, step
            assert step["selection"] == start["selection"], step
            if expected == initial:
                assert step["row"] == start["row"] and abs(step["y"] - start["y"]) < .01
    assert abs(next(trace)["offset"] - ref["bottom"]) < .26
    assert next(trace, None) is None


def verify_selection(result, long):
    rows = result["trace"]
    assert len(rows) == (17 if long else 12)
    samples = {"第一问": "第一问 abc\n", "第二问": "第二问 def\n",
               "甲段": "甲段 first\n乙段 second\n", "丙段": "丙段 third\n丁段 fourth\n"}
    complete = "".join(f"阅读段落 {i:03}\n" for i in range(1, 201))
    for row in rows:
        action = row["action"]
        if long:
            if action == "partial":
                text, y = "读段落 027\n阅读段落 ", 1110.046667
            else:
                text = complete
                y = 1000 if action in ("ctrl", "space", "shiftSpace") else 7125.523333
        else:
            text, y = samples[row["target"]], 0
        assert row["focus"] and row["text"] == text, (row["target"], action, row["text"][:40])
        assert abs(row["offset"] - y) < .26, (action, row["offset"], y)
    for i in range(0, len(rows), 3) if not long else [0]:
        same = rows[i:i+3] if not long else rows[:-1]
        assert len({(r["location"], r["length"], round(r["lineY"] + r["offset"], 4)) for r in same}) == 1


def math_reference():
    return json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-math-lines-20261214/kuma.json").read_text())


def verify_fence_keys(result, mode):
    base = ROOT / f"tests/performance-baselines/macos-ai-{mode}-20261214"
    ref = json.loads((base / "kuma.json").read_text())
    for i, (row, expected) in enumerate(zip(result["trace"], ref, strict=True)):
        assert row["focus"] and row["offset"] == 0, (i, row)
        assert row["range"] == expected["range"] and row["copy"] == expected["copy"], (i, row, expected)


def verify_fence_clicks(result):
    base = ROOT / "tests/performance-baselines/macos-ai-fence-clicks-20261214"
    ref = json.loads((base / "kuma.json").read_text())
    fixture = (HERE.parent / "ai_fenced_code_native/fixture.md").read_text()
    blocks = re.findall(r"^`{3}[^\n]*\n([\s\S]*?)\n`{3}", fixture, re.M)
    for i, (row, bounds) in enumerate(zip(result["trace"], (r for pair in ref for r in pair), strict=True)):
        assert row["range"] == bounds and row["focus"] and row["offset"] == 0, (i, row)
        assert row["copy"] == blocks[1 if i < 14 else 2][slice(*bounds)], (i, row)


def verify_fence_selection(result, narrow):
    base = ROOT / "tests/performance-baselines/macos-ai-fence-selection-20261214"
    expected = json.loads((base / ("kuma-450.json" if narrow else "kuma.json")).read_text())
    for actual, reference in zip(result["fragments"], expected, strict=True):
        for box, ref in zip(actual, reference, strict=True):
            assert all(abs(x-y) < (.04 if narrow else .03) for x,y in zip(box, ref, strict=True)), (box, ref)
    assert result["copies"] == json.loads((base / "copies.json").read_text())


def verify_code_selection(result, wrapped=False):
    sample = "code-wrap" if wrapped else "code-selection"
    base = ROOT / f"tests/performance-baselines/macos-ai-reader-{sample}-20261214"
    tolerance = .025 if wrapped else .01
    if wrapped:
        # The view can paint the same surfaces again while settling focus.
        papers = json.loads((base / "papers.json").read_text())
        assert result["papers"] and len(result["papers"]) % len(papers) == 0
        for i, box in enumerate(result["papers"]):
            ref = papers[i % len(papers)]
            assert all(abs(x-y) < tolerance for x,y in zip(box, ref, strict=True)), (box, ref)
    expected = json.loads((base / "kuma.json").read_text())
    for actual, reference in zip(result["fragments"], expected, strict=True):
        for box, ref in zip(actual, reference, strict=True):
            assert all(abs(x-y) < tolerance for x,y in zip(box, ref, strict=True)), (box, ref)
    assert result["copies"] == json.loads((base / "copies.json").read_text())


def verify_multiline(result):
    base = ROOT / "tests/performance-baselines/macos-ai-reader-math-multiline-20261214"
    expected = json.loads((base / "kuma.json").read_text())
    for actual, reference in zip(result["fragments"], expected, strict=True):
        for box, ref in zip(actual, reference, strict=True):
            assert all(abs(x-y) < .005 for x,y in zip(box, ref, strict=True)), (box, ref)
    fraction = r" $\dfrac{1}{2}$ "
    subscript = r" $x_{\dfrac{1}{2}}$ "
    full = "乙"*50 + fraction + "丙"*70
    assert result["copies"] == [
        full, "乙"*12+fraction+"丙"*38, fraction+"丙"*38, "乙"*12+fraction,
        " $x^2$ 后文\n"+full+"\n"+subscript+"后", "丙"*37+"\n"+subscript+"后文\n阅读段"]


def verify_math_selection(result):
    base = ROOT / "tests/performance-baselines/macos-ai-reader-math-selection-20261214"
    expected = json.loads((base / "kuma.json").read_text())
    for box, ref in zip(result["boxes"], expected, strict=True):
        assert all(abs(x-y) < .005 for x,y in zip(box, ref, strict=True)), (box, ref)
    copies = []
    for n, text in enumerate(json.loads((base / "paragraphs.json").read_text()), 1):
        copies.append(re.sub(r"\$[^$]+\$", r" \g<0> ", text))
        if 2 <= n <= 5:
            copies.extend(["后文", " "+text[:-2]+" "])
    assert result["copies"] == copies, result["copies"]


def verify_math_height(result, mode):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-math-height-20261214/kuma.json").read_text())[mode]
    offsets = [0]*7 + ([0, 42, 84] if mode == "math-tall" else [0]) + [0]
    for row, offset, y in zip(result["lines"], offsets, ref["baselines"], strict=True):
        assert row[1:3] == [offset, 48] and abs(row[3]-y) < .005, row
    for box, expected in zip(result["formulas"], ref["formulas"], strict=True):
        assert all(abs(x-y) < .005 for x,y in zip(box, expected, strict=True)), box


def verify_math_wrap(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-math-wrap-20261214/kuma.json").read_text())
    for row, (paragraph, offset, x, baseline) in zip(result["lines"], ref["lines"], strict=True):
        assert row[:3] == [paragraph, offset, x], row
        # The attachment origin is its bottom edge, not a text baseline.
        if paragraph not in (6, 7):
            assert abs(row[3]-baseline) < .005, row
        expected = 28 + (38 if paragraph in (2, 5, 9) else 37)/300
        assert abs(row[4]-expected) < .0001, row
    for box, expected in zip(result["formulas"], ref["formulas"], strict=True):
        assert all(abs(x-y) < .005 for x,y in zip(box, expected, strict=True)), box


def verify_math_lines(result):
    rows = result["baselines"]
    assert len(rows) == 200
    for number, expected in math_reference()["long"]:
        assert abs(rows[number-1] - expected) < .01, (number, rows[number-1], expected)
    for first, second in zip(rows, rows[1:199]):
        assert abs(second - first - (38 + 37/300)) < .0001, (first, second)


def verify_mixed(result):
    geometry = math_reference()
    points = result["positions"]
    for start, xs in zip((0, 28), geometry["x"]):
        for i, x in enumerate(xs, start):
            assert abs(points[i][1] - x) < .025, (i, points[i], x)
    # Sample text rather than the attachment origin in the formula-first paragraph.
    for index, y in zip((0, 28, 57, 61, 66), geometry["baselines"]):
        assert abs(points[index][4] - y) < .01, (index, points[index], y)
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-mixed-20261214/kuma.json").read_text())
    trace = iter(result["trace"])
    for paragraph, start, end, expected in ref["selections"]:
        copied, row = next(trace)["copy"], next(trace)
        base = 300 + sum(len(s)+2 for s in ref["paragraphs"][:paragraph-27])
        assert row["focus"] == "text" and abs(row["offset"]-1000) < .26, row
        assert row["range"] == [base+start, end-start], (row, start, end)
        assert row["text"].replace("\ufffc"," ") == ref["paragraphs"][paragraph-27][start:end], row
        assert copied == expected, (row, copied, expected)
        if start != end:
            assert row["affinity"] == 1, row
    assert next(trace, None) is None


def verify_clicks(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-clicks-20261214/kuma.json").read_text())
    assert len(result["trace"]) == len(ref)
    for row, (name, (anchor, end)) in zip(result["trace"], ref.items()):
        assert row["step"] == name and row["focus"] == "text", row
        question = name in ("question", "wholeQuestion")
        base = 5 if question else 300
        text = "核对阅读" if question else "阅读段落 Alpha beta-42, don't 中文。\n\n下一段 Gamma"
        low, high = sorted((anchor, end))
        assert row["range"] == [base+low, high-low] and row["text"] == text[low:high], (row, name)
        assert row["affinity"] == int(end > anchor), row
        assert abs(row["offset"] - (0 if question else 1000)) < .26, row
        assert abs(row["line27"] + row["offset"] - result["trace"][0]["line27"] - 1000) < .26, row


def verify_edges(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-edges-20261214/kuma.json").read_text())
    trace = iter(result["trace"])
    answer = "\n\n".join(f"阅读段落 {i:03}" for i in range(1, 201)) + "\n"
    for group, anchor, active in [("caret",301,301), ("reverse",315,301), ("question",6,6), ("forward",301,315)]:
        question = group == "question"
        base, text = (5, "核对阅读\n") if question else (40, answer)
        for key, pos, offset in zip(ref["keys"], ref[group], ref["offsets"]):
            end = base + len(text) if pos == "end" else base + max(0, pos[0]-1)*10 + pos[1]
            for name, target, y in [(group,active,1000), (key,end,offset)]:
                row = next(trace)
                start, stop = sorted((anchor,target))
                assert row["step"] == name and row["focus"] == "text", row
                assert row["range"] == [start, stop-start], (row, target)
                assert row["text"] == text[start-base:stop-base], row
                assert abs(row["offset"] - (0 if question else y)) < .26, row
                if start != stop:
                    assert row["affinity"] == int(target > anchor), row
    assert next(trace, None) is None


def verify_wrap(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-wrap-20261214/kuma.json").read_text())
    starts = [300, 312, 315, 327, 426]
    rows = []
    copied = None
    for row in result["trace"]:
        if "copy" in row:
            copied = row["copy"]
        else:
            rows.append((row, copied if copied is not None else row["text"]))
            copied = None
    assert len(rows) == len(ref["positions"])
    for i, ((row, clipboard), (paragraph, index)) in enumerate(zip(rows, ref["positions"])):
        anchor = 307 if i < 15 else 426
        end = starts[paragraph - 27] + index
        assert row["range"] == [anchor, end - anchor], (row, end)
        assert row["focus"] == "text" and abs(row["offset"] - ref["offset"]) < .26, row
        assert abs(row["line27"] - rows[0][0]["line27"]) < .26, row
        if i >= 15:
            assert clipboard == ref["clipboard"][i - 15], (row, clipboard)


def verify_modifiers(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-modifiers-20261214/kuma.json").read_text())
    rows = iter(result["trace"])
    text = "\n\n".join(f"阅读段落 {i:03}" for i in range(26, 30))

    def verify(row, anchor, end):
        start, stop = sorted((anchor, end))
        assert row["focus"] == "text" and abs(row["offset"] - ref["offset"]) < .26, row
        assert row["range"] == [start, stop - start], (row, end)
        assert row["text"] == text[start-290:stop-290], row
        if start != stop:
            assert row["affinity"] == int(end > anchor), row

    for name, anchor, active in [("caret",301,301), ("forward",301,315), ("reverse",315,301),
                                 ("first",301,301), ("last",315,315)]:
        for i, end in enumerate(ref[name]):
            if not i or name not in ("first", "last"):
                initial = next(rows)
                assert initial["step"] == name
                verify(initial, anchor, active)
            verify(next(rows), anchor, end)
    assert next(rows, None) is None


def verify_carets(result):
    ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-reader-caret-20261214/kuma.json").read_text())
    trace = iter(result["trace"])
    for name in ["reverse", "forward", "caret", "question", "gutter", "gutter"]:
        expected = ref["selection"].replace("\r\n", "\n\n") if name in ("reverse", "forward") else ""
        for i, offset in enumerate(ref[name]):
            row = next(trace)
            if i == 0:
                assert row["step"] == name
                start = row
            assert row["focus"] == ("viewport" if name == "gutter" else "text"), row
            assert row["range"] == start["range"] and row["text"] == expected, row
            assert abs(row["offset"] - offset) < .26, row
            assert abs(row["line27"] - start["line27"] + offset - ref[name][0]) < .26, row
    assert next(trace, None) is None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/cold/native", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--executable", type=Path, help="Reuse a probe compiled with these fixtures")
    parser.add_argument("--measure", type=int, default=0)
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument("--baseline-sources", type=Path)
    baseline.add_argument("--baseline-executable", type=Path)
    parser.add_argument("--with-practice", action="store_true")
    parser.add_argument("--ordinary-first-turn", action="store_true")
    parser.add_argument("--mode", default="all", choices=("all", "motion", "live", "geometry", *KEY_MODES))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    project, core, home = (run / folder for folder in ("ColdProject", "core", "home"))
    project.mkdir()
    home.mkdir()
    store = seed(project, core, args.with_practice, args.ordinary_first_turn)
    if args.mode in KEY_MODES:
        fixture = json.loads(store.read_text())
        chat = fixture["Conversations"][0]
        chat["Turns"] = chat["Turns"][:1]
        turn = chat["Turns"][0]
        chat["ReadingTurnId"] = turn["Id"]
        turn["Question"] = "核对阅读"
        turn.pop("RevisionHistory", None)
        turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(f"阅读段落 {i:03}" for i in range(1, 201))
        if args.mode == "math-multiline":
            samples = ROOT / "tests/performance-baselines/macos-ai-reader-math-multiline-20261214/paragraphs.json"
            paragraphs = turn["Answer"].split("\n\n")
            paragraphs[:4] = json.loads(samples.read_text())
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode in ("math-selection", "code-selection", "code-plain", "code-wrap"):
            sample = "code-selection" if args.mode == "code-plain" else args.mode
            samples = ROOT / f"tests/performance-baselines/macos-ai-reader-{sample}-20261214/paragraphs.json"
            paragraphs = turn["Answer"].split("\n\n")
            paragraphs[:8] = json.loads(samples.read_text())
            if args.mode == "code-plain":
                paragraphs[0] = paragraphs[0].replace("**", "")
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode in ("math-asymmetric", "math-tall"):
            samples = ROOT / "tests/performance-baselines/macos-ai-reader-math-height-20261214/paragraphs.json"
            paragraphs = turn["Answer"].split("\n\n")
            paragraphs[:8] = json.loads(samples.read_text())[args.mode]
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode in ("math-wrap", "math-bold"):
            paragraphs = turn["Answer"].split("\n\n")
            first = "前**文**" if args.mode == "math-bold" else "前文"
            paragraphs[5:8] = ["$x^2$", "$x^2$后文", "前文$x^2$"]
            paragraphs[:4] = [first+"$x^2$后文", "甲"*100, "乙"*50+"$x^2$"+"丙"*70, "丁"*90+"$x^2$尾"]
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode == "math-lines":
            paragraphs = ["前**粗体**后 `foo_bar.txt` 测$x^2$试 end"] * 199 + ["阅读段落 200"]
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode == "mixed":
            paragraphs = turn["Answer"].split("\n\n")
            paragraphs[26:30] = ["前**粗体**后 `foo_bar.txt` 测$x^2$试 end", "Hello **bold** word `a+b` tail",
                                 "$x^2$后文", "前文$x^2$"]
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode == "clicks":
            paragraphs = turn["Answer"].split("\n\n")
            paragraphs[26:28] = ["阅读段落 Alpha beta-42, don't 中文。", "下一段 Gamma"]
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode == "wrap":
            paragraphs = turn["Answer"].split("\n\n")
            paragraphs[26:31] = ["甲乙丙丁戊己庚辛壬癸", "短", "壹贰叁肆伍陆柒捌玖拾", "始" + "字"*95 + "终", "前$x^2$后文"]
            turn["Answer"] = turn["Segments"][0]["Text"] = "\n\n".join(paragraphs)
        if args.mode in ("fence-selection", "fence-narrow", "fence-clicks", "fence-keys", "fence-direction", "fence-home"):
            turn["Question"] = "验证围栏"
            fence_file = ROOT / "tests/TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md"
            turn["Answer"] = turn["Segments"][0]["Text"] = fence_file.read_text().rstrip("\n")
        if args.mode == "select":
            chat["Turns"] = []
            for i, (q, a) in enumerate([("第一问 abc", "甲段 first\n\n乙段 second"), ("第二问 def", "丙段 third\n\n丁段 fourth")], 1):
                chat["Turns"].append(dict(turn, Id=f"cold-{i}", Question=q, Answer=a,
                    Segments=[{"Id": "answer", "Kind": "final", "Text": a, "CreatedAt": STAMP}]))
        store.write_text(json.dumps(fixture, ensure_ascii=False))
    bridge = args.bridge.resolve()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home))
    if args.mode in KEY_MODES and args.measure:
        env["TEXEED_KEY_METRICS"] = "1"
    if args.with_practice:
        env["TEXEED_TEST_COLD_PRACTICE"] = "1"
    probes = [("candidate", args.executable.resolve() if args.executable else build(args.sources, run / "candidate"))]
    if args.baseline_sources or args.baseline_executable:
        if not args.measure:
            parser.error("the baseline requires --measure")
        old = args.baseline_executable.resolve() if args.baseline_executable else build(args.baseline_sources, run / "baseline")
        probes.insert(0, ("baseline", old))
    measurements = []
    mode = {"math-asymmetric": "math-tall", "code-plain": "code-selection", "code-wrap": "code-selection"}.get(args.mode, args.mode)
    for sample in range(args.measure + 1):
        pair = {}
        for name, probe in probes[::(-1 if sample % 2 else 1)]:
            trace = run / f"{name}-frames-{sample}.json"
            # An accessory window can miss key-window acquisition before
            # measurement. Restart only this setup failure, never a key trial.
            for attempt in range(3):
                result = subprocess.run([probe, project, store, trace, "measure" if args.measure and args.mode not in KEY_MODES else mode],
                                        env=dict(env, TEXEED_RECORD_COLD_BASELINE="1" if name == "baseline" else "0"),
                                        timeout=45, capture_output=True, text=True)
                if result.stderr:
                    print(result.stderr, file=sys.stderr, flush=True)
                if (mode != "fence-home" or result.returncode != 1 or result.stdout.strip() or
                        not result.stderr.rstrip().endswith("FAIL: timed out: selection focus")):
                    break
                print(name, sample, "focus setup failed", attempt+1, flush=True)
            print(name, sample, result.stdout, sep=" ", flush=True)
            result.check_returncode()
            if mode in ("fence-keys", "fence-direction", "fence-home") and name == "candidate":
                verify_fence_keys(json.loads(result.stdout), mode)
            if mode == "fence-clicks" and name == "candidate":
                verify_fence_clicks(json.loads(result.stdout))
            if mode in ("fence-selection", "fence-narrow") and name == "candidate":
                verify_fence_selection(json.loads(result.stdout), mode == "fence-narrow")
            if mode == "code-selection" and name == "candidate":
                verify_code_selection(json.loads(result.stdout), args.mode == "code-wrap")
            if mode == "math-multiline" and name == "candidate":
                verify_multiline(json.loads(result.stdout))
            if mode == "math-selection" and name == "candidate":
                verify_math_selection(json.loads(result.stdout))
            if mode == "math-tall" and name == "candidate":
                verify_math_height(json.loads(result.stdout), args.mode)
            if args.mode in ("math-wrap", "math-bold") and name == "candidate":
                verify_math_wrap(json.loads(result.stdout))
            if args.mode == "math-lines" and name == "candidate":
                verify_math_lines(json.loads(result.stdout))
            if args.mode == "mixed" and name == "candidate":
                verify_mixed(json.loads(result.stdout))
            if args.mode == "clicks" and name == "candidate":
                verify_clicks(json.loads(result.stdout))
            if args.mode == "edges" and name == "candidate":
                verify_edges(json.loads(result.stdout))
            if args.mode == "wrap" and name == "candidate":
                verify_wrap(json.loads(result.stdout))
            if args.mode == "modifiers" and name == "candidate":
                verify_modifiers(json.loads(result.stdout))
            if args.mode == "carets" and name == "candidate":
                verify_carets(json.loads(result.stdout))
            if args.mode in ("select", "long-select") and name == "candidate":
                verify_selection(json.loads(result.stdout), args.mode == "long-select")
            if args.mode == "keys" and name == "candidate":
                verify_keys(json.loads(result.stdout))
            if not args.measure and args.mode == "geometry":
                (run / "geometry.json").write_text(json.dumps(json.loads(result.stdout), indent=2, ensure_ascii=False) + "\n")
            if args.measure:
                pair[name] = json.loads(result.stdout.splitlines()[0])
        if args.measure and sample:
            measurements.append(pair)
    if measurements:
        (run / "measurements.json").write_text(json.dumps(measurements, indent=2, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
