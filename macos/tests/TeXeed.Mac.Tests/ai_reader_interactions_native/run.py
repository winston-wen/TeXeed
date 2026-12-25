#!/usr/bin/env python3
"""Exercise mixed AI reading controls using local AppKit and an isolated Responses fixture."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from threading import Thread
from time import monotonic, sleep

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T02:00:00Z"
SHORT_SUM = "x_1 + x_2 + x_3"
LONG_SUM = " + ".join(f"x_{{{index}}}" for index in range(1, 37))


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.server.requests.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        answer = "练习已可靠提交。"
        if self.server.notebook is not None and len(self.server.requests) == 3:
            answer = "修改后的练习已提交。"
        if self.server.notebook is not None and len(self.server.requests) == 2:
            notebook = self.server.notebook
            turns = json.loads(notebook.read_text())["Conversations"][0]["Turns"]
            fields = {
                f"text:field{i}": {"result": result, "comment": "这是一条合成的长评语，用于核对提示内容是否会参与表格排版。" * 5}
                for i, result in enumerate(("correct", "incorrect", "uncertain"), 1)
            }
            grading = {"forms": [{"turn": "table-long", "submission": turns[-2]["Id"], "fields": fields}]}
            notebook.with_name("grade-requested").touch()
            release = notebook.with_name("release-grade")
            deadline = monotonic() + 10
            while not release.exists() and monotonic() < deadline:
                sleep(0.01)
            answer = "请查看原题旁的反馈。\n\n```texeed-grade\n" + json.dumps(grading, ensure_ascii=False) + "\n```"
        final = {"type": "response.completed", "response": {"output": [
            {"type": "message", "role": "assistant",
             "content": [{"type": "output_text", "text": answer}]}
        ]}}
        body = ("data: " + json.dumps(final, ensure_ascii=False) + "\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def seed(project, core, *, pointers=False, practice_focus=None, practice_timestamp=None, inline_practice=False,
         inline_practice_source_breaks=False):
    sections = []
    for i in range(1, 4):
        paragraphs = "\n\n".join(f"第 {i} 组说明 {n}：这里是用于定位的普通正文。" for n in range(35))
        heading = f"## 第 {i} 组"
        reference = fr"\eqref{{wide-{i}}}"
        equation = LONG_SUM if pointers and i == 2 else SHORT_SUM
        formula = fr"$${equation}\label{{wide-{i}}}$$"
        extra_columns = 7 if i == 2 else 0
        headers = ["项目", "公式", "链接", "输入", "空白", "引用"] + ["宽表格额外列"] * extra_columns
        link = f"[第{i}表链接](#missing)"
        if i == 2:
            link += " [同轮公式链接](#wide-2)"
        cells = [f"第{i}表文字", f"$x+{i}$", link, f"{{{{text:field{i}}}}}", "", reference]
        cells += [f"第{j}列额外文本" for j in range(extra_columns)]
        table = "\n".join("| " + " | ".join(row) + " |" for row in (headers, ["---"] * len(headers), cells))
        sections.append(f"{paragraphs}\n\n{heading}\n\n{formula}\n\n{table}\n\n表后观察点{i}。")
    response = "\n\n".join(sections) + "\n\n" + "后" * 2000
    if practice_focus:
        prose = "\n\n".join(f"表前远距离段落 {i}。仅用于隔离键盘测试。" for i in range(1, 35)) + "\n\n" if practice_focus == "distant" else ""
        header = ["本行练习单选项", "填写", "附件"] + ["宽表格额外列"] * 4 + ["远端"]
        body = ["{{radio:choice:a:甲}} {{radio:choice:b:乙}}", "{{text:table-text}}", "{{file:attachment:材料}}"]
        body += [f"第{i}列额外文本" for i in range(4)] + ["{{text:far}}"]
        table = "\n".join("| " + " | ".join(row) + " |" for row in (header, ["---"] * len(header), body))
        response = f"{{{{text:pre}}}}\n\n{prose}{table}\n\n{{{{textarea:post}}}}\n\n这是表后另一段独立正文。"

    def turn(identity, question, answer):
        return {"Id": identity, "Question": question, "Prompt": question, "Answer": answer, "CreatedAt": STAMP,
                "SentAt": STAMP, "AnsweredAt": STAMP,
                "Segments": [{"Id": "answer", "Kind": "final", "Text": answer, "CreatedAt": STAMP}]}

    long_turn = turn("table-long", "测试", response)
    long_turn["texeedFormProtocolVersion"] = 1
    later = [turn(f"short-{i}", f"后续问题 {i}", "后续回答。") for i in range(1, 13)]
    for item in later[:2]:
        item["Collapsed"] = True
    if pointers:
        quote = "这里是用于定位的普通正文"
        later[2]["SentAnnotations"] = [{"Id": "pointer-reference", "Number": 1, "Question": "", "Title": "原文",
                                        "AnswerAnchor": {"TurnId": "table-long", "SegmentId": "answer", "Quote": quote,
                                                         "Offset": response.index(quote), "Length": len(quote), "Revision": "original"}}]
    if practice_focus:
        long_turn["Question"] = "用键盘检查练习顺序"
        for key in ("SentAt", "AnsweredAt", "Segments"):
            del long_turn[key]
        if practice_timestamp:
            long_turn["SentAt"] = practice_timestamp
        values = {"text:pre": "前置", "text:table-text": "甲乙丙丁", "radio:choice": "a",
                  "text:far": "远端", "textarea:post": "第一行\n第二行"}
        long_turn["texeedFormDraftV1"] = values
        later = []
        if practice_focus == "distant":
            after = "\n\n".join(f"下一轮独立正文 {i}。仅用于隔离键盘测试。" for i in range(1, 9))
            later = [turn(f"separator-{i}", f"分隔轮次 {i}", after) for i in range(1, 13)]
        next_turn = turn("nav-next", "下一轮测试", "独立下一轮正文。\n\n| 项目 | 输入 |\n|---|---|\n| 下一轮表格 | {{text:next-turn}} |")
        next_turn["texeedFormProtocolVersion"] = 1
        later.append(next_turn)
        if practice_focus == "locked":
            submission = {"TurnId": long_turn["Id"], "Values": values, "Attachments": {}}
            long_turn["texeedFormLockedV1"] = submission
            submitted = turn("submitted", "合成的提交历史", "已接收。")
            submitted["texeedFormSubmissionsV1"] = [submission]
            later.append(submitted)
    conversation = {"Id": "root", "Title": "本地表格阅读夹具", "Draft": "", "Permission": 2,
                    "Turns": [long_turn] + later}
    if inline_practice:
        body = (ROOT / "tests/performance-fixtures/ai-inline-practice.md").read_text().rstrip()
        if inline_practice_source_breaks:
            body = body.replace("甲后文字。", "甲后文字。\n甲续行标记。")
            body = body.replace("乙前文字 {{text:answer}} 乙中", "乙前文字\n{{text:answer}}\n乙中")
        mixed = turn("inline-practice", "逐行核对混排", body)
        mixed["texeedFormProtocolVersion"] = 1
        mixed["texeedFormDraftV1"] = {"radio:path": "math", "text:answer": "已有答案"}
        conversation.update(Draft="保留独立的下一条草稿", Turns=[mixed])
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    notebook.write_text(json.dumps({"ActiveConversationId": "root", "Conversations": [conversation]}, ensure_ascii=False))
    return notebook


def warm_math(bridge, env, wide):
    specs = [dict(source=f"x+{i}", display=False) for i in range(1, 4)]
    specs.append(dict(source=SHORT_SUM, display=True))
    if wide:
        specs.append(dict(source=LONG_SUM, display=True))
    call = subprocess.run([bridge], env=env, input=json.dumps(dict(command="aiMathAssets", mathSpecs=specs)),
                          text=True, capture_output=True, timeout=60, check=True)
    payload = json.loads(call.stdout)
    assert payload["ok"] and len(payload["result"]) == len(specs), payload
    assert all(asset["asset"] and not asset["error"] for asset in payload["result"]), "Fixture formulas must compile"


def compare(actual, expected):
    assert len(actual) == len(expected) and all(abs(a - b) <= 0.02 for a, b in zip(actual, expected)), (actual, expected)


def verify_practice_focus(report, scenario, full_panel=False, status=False):
    reference = json.loads((ROOT / "tests/performance-baselines/macos-ai-practice-focus-20261208/kuma.json").read_text())
    current_table = json.loads((ROOT / "tests/performance-baselines/macos-ai-practice-table-focus-20261208/kuma.json").read_text())
    initial_field = "table-text" if full_panel and scenario == "locked" else "pre"
    assert report["initial"]["focus"] == initial_field, report["initial"]
    if scenario == "locked":
        assert report["initial"]["popup"] and not report["initial"]["commandFocused"]
        assert report["open"]["focus"] == initial_field and report["open"]["commandFocused"]
        assert report["escape"]["focus"] == initial_field and not report["escape"]["popup"]
        assert report["reverse"]["focus"] == "pre" and report["reverse"]["popup"]
        return

    assert report["leading"]["focus"] == "reader"
    assert [step["focus"] for step in report["forward"]] == reference["forward"]
    assert [step["focus"] for step in report["backward"]] == reference["backward"]
    assert not any(step["popup"] for step in report["forward"] + report["backward"])
    forward = {step["focus"]: step for step in report["forward"]}
    compare([forward["far"]["tableViewportWidth"], forward["far"]["x"], forward["far"]["horizontalEdges"][1]],
            [current_table["clip"][2], current_table["farOffset"], 0])
    if scenario == "normal":
        assert [step["focus"] for step in report["arrows"]] == reference["arrows"]
        assert report["checked"] == ["甲"] and report["caret"] == reference["caret"]
        assert report["leftClipped"]["focus"] == "attachment" and report["leftClipped"]["x"] == 0
        assert report["rightClippedBefore"]["focus"] == "attachment" and report["rightClippedAfter"]["focus"] == "far"
        compare([report["rightClippedAfter"]["x"] - report["rightClippedBefore"]["x"]], [reference["rightReveal"]])
        compare([step["y"] for step in report["forward"][:6]], [report["initial"]["y"]] * 6)
        if full_panel:
            table = report["table"]
            compare([*table["clip"][2:], table["documentWidth"], table["outer"][3], table["rail"][3]],
                    [*current_table["clip"][2:], current_table["documentWidth"], current_table["outer"][3], 12])
            for column, expected in zip(table["columns"], current_table["columns"], strict=True):
                compare(column, expected)
            table_top = table["outer"][1] + table["readerOffset"]
            assert abs(table_top - current_table["outer"][1]) < 0.12, table
            for name, expected in current_table["focusedFields"].items():
                entry = forward[name]
                x, y, width, height = entry["focusRect"]
                compare([x, y + entry["y"] - table_top, width, height], expected)
            if "tabTransitions" in report:
                matrix = current_table["tabMatrix"]
                for transition, start in zip(report["tabTransitions"], matrix["starts"], strict=True):
                    before, focused, origin, settled = (transition[stage] for stage in ("before", "focused", "origin", "settled"))
                    assert before["focus"] == matrix["focus"][0], transition
                    assert all(stage["focus"] == matrix["focus"][1] for stage in (focused, origin, settled)), transition
                    compare([before["x"], focused["x"], origin["x"], settled["x"]],
                            [start, start, matrix["firstRenderOffset"], matrix["settledOffset"]])
                    compare([focused["y"], origin["y"], settled["y"]], [before["y"]] * 3)
                reverse = report["reverseTabTransition"]
                expected_reverse = matrix["reverse"]
                assert reverse["before"]["focus"] == expected_reverse["from"], reverse
                assert reverse["focused"]["focus"] == reverse["settled"]["focus"] == expected_reverse["to"], reverse
                compare([reverse["focused"]["x"], reverse["settled"]["x"]],
                        [expected_reverse["start"], expected_reverse["settledOffset"]])
                interrupted = report["tabInterruptedByScroll"]
                assert interrupted["focus"] == "far", interrupted
                compare([interrupted["x"]], [160])
            if "displayTransitions" in report:
                for transition, start in zip(report["displayTransitions"], current_table["tabMatrix"]["starts"], strict=True):
                    compare([transition["start"], transition["origin"]["x"], transition["settled"]["x"]],
                            [start, 0, current_table["farOffset"]])
                    assert transition["origin"]["focus"] == transition["settled"]["focus"] == "far", transition
                    painted = [frame["offset"] for frame in transition["frames"] if frame["offset"] is not None]
                    assert 0 in painted and painted[-1] > 0, transition
                    after_origin = painted[painted.index(0):]
                    first_target = next(index for index, offset in enumerate(after_origin) if offset > 0)
                    assert all(offset > 0 for offset in after_origin[first_target:]), transition
            before, after = report["beforeFirstLeft"], report["firstLeft"]
            assert before["focus"] == after["focus"] == "甲"
            assert (before["x"], before["y"], before["focusRect"]) == (after["x"], after["y"], after["focusRect"])
            compare([forward["reply"]["focusRect"][3]], [43.5])
            question, sent, answer, reply, composer = report["afterReply"]
            assert question["focus"] == "reader" and "下一轮测试" in question["focusedText"], question
            assert sent["focus"].endswith("发送"), sent
            assert answer["focus"] == "reader" and answer["focusedText"] == "独立下一轮正文。", answer
            assert reply["focus"] == "reply" and composer["focus"] == "AI 对话输入", report["afterReply"]
    else:
        assert not report["initial"]["tableMounted"] and forward["table-text"]["tableMounted"]
        compare([forward["table-text"]["verticalEdges"][1], report["backward"][-1]["verticalEdges"][0]], [0, 0])
        if ink := report.get("firstTableFocusInk"):
            kuma = json.loads((ROOT / "tests/performance-baselines/macos-ai-practice-leading-gap-20261209/kuma.json").read_text())
            expected = kuma["distant"]["status" if status else "noStatus"]
            clip_start, clip_end = ink["clip"]
            earliest = next(row["paragraph"] for row in ink["paragraphs"] if row["ink"][1] > clip_start and row["ink"][0] < clip_end)
            assert earliest == expected["firstPainted"], ink
            assert abs(forward["table-text"]["y"] - expected["documentY"]) < 0.3, forward["table-text"]
            initial = report["initial"]
            field_bottom = initial["focusRect"][1] + initial["focusRect"][3] - initial["viewport"][1] + initial["y"]
            first_line = next(row["line"][0] for row in ink["paragraphs"] if row["paragraph"] == 1)
            compare([first_line - field_bottom], [kuma["leadingProseGapDip"]])
        for side, focus in (("bottom", "table-text"), ("top", "pre")):
            before = report[f"{side}ClippedBefore"]
            after = report[f"{side}ClippedAfter"]
            assert after["focus"] == focus
            compare([after["y"] - before["y"], after["verticalEdges"][side == "bottom"]], [reference[f"{side}Reveal"], 0])


def verify_mixed_geometry(report):
    reference = json.loads((ROOT / "tests/performance-baselines/macos-ai-mixed-table-layout-20261208/kuma.json").read_text())
    for table, target in zip(report["tables"], reference["tables"], strict=True):
        compare([table["viewport"], table["document"], table["height"], table["totalHeight"]], target["dimensions"])
        for component in ("widths", "field", "formula"):
            compare(table[component], target[component])
        compare(table["header"], reference["header"])
        assert [part["text"] for part in table["link"]] == [part["text"] for part in target["link"]], table
        for part, original in zip(table["link"], target["link"], strict=True):
            compare(part["position"], original["position"])
    compare([report["widened"]["height"]], [reference["tables"][0]["dimensions"][2]])
    assert [line["text"] for line in report["widened"]["link"]] == ["第2表链接 同轮公式链接"], report["widened"]
    compare([report["restored"]["height"]], [reference["tables"][1]["dimensions"][2]])
    assert report["restored"]["link"] == report["tables"][1]["link"], report["restored"]


def verify_mixed_grading(live, cold, symbol_font):
    layout = json.loads((ROOT / "tests/performance-baselines/macos-ai-mixed-table-layout-20261208/kuma.json").read_text())
    reference = json.loads((ROOT / "tests/performance-baselines/macos-ai-mixed-table-grading-20261208/kuma.json").read_text())
    for locked, graded, expected, base in zip(live["locked"], live["graded"], reference["live"], layout["tables"], strict=True):
        for table in (locked, graded):
            compare([table[key] for key in ("viewport", "document", "height", "totalHeight")], base["dimensions"])
            compare(table["widths"], base["widths"])
            compare(table["field"], base["field"])
        compare(locked["input"], base["field"])
        compare(graded["input"], expected["input"])
        compare(graded["mark"], expected["mark"])
        assert graded["link"] == locked["link"]
    for table, expected, base in zip(cold, reference["cold"], layout["tables"], strict=True):
        compare([table["document"], table["height"], table["totalHeight"]], [expected["document"], *base["dimensions"][2:]])
        for key in ("widths", "field", "input", "mark"):
            compare(table[key], expected[key])
        assert [line["text"] for line in table["link"]] == [line["text"] for line in base["link"]]
    for stage in (live["graded"], cold):
        for i, (table, symbol) in enumerate(zip(stage, ("✓", "✕", "?"), strict=True)):
            assert table["symbol"] == symbol and table["help"] == table["tooltip"]
            compare([table["markBaseline"]], [reference["markBaseline"]])
            if i != 1 or symbol_font:
                assert table["font"] == ("SegoeUISymbol" if i == 1 else "IBMPlexSans"), table
    edited = live["edited"]
    compare(edited["input"], layout["tables"][1]["field"])
    compare(live["resubmitted"][1]["input"], layout["tables"][1]["field"])
    assert edited["fieldRetainedFocus"] and edited["caret"] == len("再次作答") and edited["displacement"] <= 0.02, edited
    assert live["gradeDisplacement"] <= 0.02, live["gradeDisplacement"]
    assert [live["resubmitted"][i]["symbol"] for i in (0, 2)] == ["✓", "?"]


def build(sources, run, baseline=False, extra_fonts=()):
    snapshot = run / "sources"
    shutil.copytree(sources, snapshot)
    delegate = snapshot / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    probe = run / "TeXeedReaderProbe.app/Contents/MacOS/TeXeedReaderProbe"
    probe.parent.mkdir(parents=True)
    fonts = probe.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    for font in extra_fonts:
        shutil.copy2(font, fonts)
    shutil.copytree(ROOT / "prototypes/ai-chat-v02/assets/ui-cursors", fonts.parent / "Cursors")
    (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AIReaderProbe", "CFBundleExecutable": probe.name,
        "CFBundlePackageType": "APPL",
    }))
    probe_source = run / "Probe.swift"
    shutil.copy2(HERE / "Probe.swift", probe_source)
    flags = ["-D", "READER_BASELINE"] if baseline else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *flags,
                    *map(str, sorted(snapshot.glob("*.swift"))), str(probe_source),
                    str(Path(__file__).resolve().with_name("TableDisplayCapture.swift")), "-o", str(probe)], check=True)
    return probe


def check_inline_practice(report, source_breaks):
    path = ROOT / "tests/performance-baselines/macos-ai-inline-practice-20261208/kuma.json"
    cases = json.loads(path.read_text())["sourceBreaks" if source_breaks else "normal"]

    def match(label, actual, expected, tolerance):
        assert abs(actual - expected) <= tolerance, (label, actual, expected)

    for pane in report:
        expected = cases.get(str(round(pane["width"])))
        if expected is None:
            continue
        assert pane["scroll"] == 0, pane
        rows = pane["lines"]
        first = next(i for i, row in enumerate(rows) if row["text"] == "开头标记。")
        last = next(i for i, row in enumerate(rows) if row["text"] == "收尾标记。")
        rows = [row for row in rows[first:last + 1] if row["text"]]
        assert len(rows) == len(expected["lines"]), rows
        for row, (label, top, height, baseline) in zip(rows, expected["lines"]):
            text = "".join(row["text"].replace("\ufffc", "").split())
            assert text == label, (text, label)
            match((label, "line top"), row["frame"][1], top, 0.12)
            match((label, "line height"), row["frame"][3], height, 0.025)
            if baseline is not None:
                match((label, "text baseline"), row["baseline"], baseline, 0.12)
        for control in pane["controls"]:
            bounds = expected["controls"][control["title"]]
            for actual, target in zip(control["frame"], bounds):
                match(control["title"], actual, target, 0.12)
        for formula in pane["formulas"]:
            match(formula["tex"], formula["baseline"], expected["formulas"][formula["tex"]], 0.12)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/reader-interactions", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--binary", type=Path, help="Reuse an already compiled candidate probe")
    parser.add_argument("--measure", type=int, default=0)
    parser.add_argument("--baseline-sources", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--pointers", action="store_true")
    parser.add_argument("--rail-paint", action="store_true")
    parser.add_argument("--mixed-geometry", action="store_true")
    parser.add_argument("--mixed-grading", action="store_true")
    parser.add_argument("--practice-focus", choices=["normal", "distant", "locked"])
    parser.add_argument("--record-practice-focus", action="store_true")
    parser.add_argument("--practice-table-tabs", action="store_true", help="Capture focus, first offset, and settled offset inside a wide table")
    parser.add_argument("--practice-table-display", action="store_true", help="Capture actual composited table frames in the fixture window")
    parser.add_argument("--full-practice-panel", action="store_true")
    parser.add_argument("--practice-status", action="store_true")
    parser.add_argument("--practice-layout", action="store_true", help="Measure first-turn paragraph and practice container geometry")
    parser.add_argument("--practice-ink", action="store_true", help="Record actual paragraph ink and clipped AppKit drawing after focusing the distant table")
    parser.add_argument("--inline-practice", action="store_true", help="Measure actual lines with prose, formula and practice controls through a resize")
    parser.add_argument("--inline-practice-source-breaks", action="store_true", help="Include source line breaks inside the exercise paragraphs")
    parser.add_argument("--record-inline-practice", action="store_true", help="Record old builds without asserting the KUMA geometry")
    parser.add_argument("--capture-practice-layout", action="store_true", help="Save the rendered inline practice rows as PDF")
    parser.add_argument("--record-grading", action="store_true", help="Record grading evidence without applying the KUMA geometry assertions")
    args = parser.parse_args()
    if args.measure and not (args.baseline_sources and args.baseline_bridge):
        parser.error("--measure needs both baseline Swift sources and baseline bridge")
    if args.inline_practice_source_breaks and not args.inline_practice:
        parser.error("--inline-practice-source-breaks needs --inline-practice")
    if args.practice_table_tabs and (not args.full_practice_panel or args.practice_focus != "normal"):
        parser.error("--practice-table-tabs needs --full-practice-panel --practice-focus normal")
    if args.practice_table_display and not args.practice_table_tabs:
        parser.error("--practice-table-display needs --practice-table-tabs")
    if args.practice_ink and (not args.full_practice_panel or args.practice_focus != "distant" or args.practice_layout):
        parser.error("--practice-ink needs the full distant practice navigation scenario")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    project, core, home = (run / name for name in ("Project", "core", "home"))
    project.mkdir()
    home.mkdir()
    matching_symbol = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI/seguisym.ttf"
    if args.mixed_grading and matching_symbol.is_file():
        font = home / "Library/Application Support/TeXeed/Fonts/WindowsUI" / matching_symbol.name
        font.parent.mkdir(parents=True)
        font.symlink_to(matching_symbol)
    metadata = (json.loads((ROOT / "tests/performance-baselines/macos-ai-timestamp-20261208/kuma.json").read_text())
                if args.practice_layout else None)
    notebook = seed(project, core, pointers=args.pointers or args.rail_paint, practice_focus=args.practice_focus,
                    practice_timestamp=metadata["sentAt"] if metadata else None, inline_practice=args.inline_practice,
                    inline_practice_source_breaks=args.inline_practice_source_breaks)
    probe = args.binary or build(args.sources, run / "candidate")
    bridge = args.bridge.resolve()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home))
    if args.inline_practice:
        flags = ["--capture-practice-layout"] if args.capture_practice_layout else []
        result = subprocess.run([probe, project, notebook, "--inline-practice", *flags], env=env, timeout=35,
                                check=True, text=True, stdout=subprocess.PIPE)
        report = json.loads(result.stdout)
        (run / "inline-practice.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        if args.capture_practice_layout:
            notebook.with_name("inline-practice.pdf").rename(run / "inline-practice.pdf")
        if not args.record_inline_practice:
            check_inline_practice(report, args.inline_practice_source_breaks)
        print("PASS: mixed inline controls, formulas, and unchanged choices and draft through resize")
        return
    if args.practice_focus:
        flags = ["--full-practice-panel"] if args.full_practice_panel else []
        if args.practice_status:
            flags.append("--practice-status")
        if args.practice_table_tabs:
            flags.append("--practice-table-tabs")
        if args.practice_table_display:
            flags.append("--practice-table-display")
        if args.practice_layout:
            flags.extend(["--practice-layout", "--capture-practice-layout"])
        if args.practice_ink:
            flags.append("--practice-ink")
        result = subprocess.run([probe, project, notebook, *flags, "--practice-focus", args.practice_focus], env=env,
                                timeout=35, text=True, stdout=subprocess.PIPE, check=True)
        report = json.loads(result.stdout)
        if args.practice_layout:
            (run / "practice-layout.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
            (run / "practice-layout.png").write_bytes(notebook.with_name("practice-layout.png").read_bytes())
            if not args.record_practice_focus:
                lines = report["lines"]
                question = next(row for row in lines if row["text"].startswith("[1]"))
                assert question["text"].endswith("用键盘检查练习顺序"), question
                saved = json.loads(notebook.read_text())["Conversations"][0]["Turns"][0]
                assert (saved["Question"], saved["Prompt"]) == ("用键盘检查练习顺序", "测试")
                following = next(row for row in report["lines"] if row["text"] == "这是表后另一段独立正文。")
                box = report["frames"]["multiline"]
                compare([following["line"][1] - box[1] - box[3]], [10])
                if args.practice_focus == "normal" and args.full_practice_panel and not args.practice_status:
                    guide = json.loads((ROOT / "tests/performance-baselines/macos-ai-practice-vertical-20261208/kuma.json").read_text())
                    sent = next(row for row in lines if row["text"].endswith(" 发送"))
                    footer = next(row for row in lines if row["text"] == "未记录 答复")
                    footer_rule = lines[lines.index(footer) + 1]
                    next_question = next(row for row in lines if row["text"].endswith("下一轮测试"))
                    current_table = json.loads((ROOT / "tests/performance-baselines/macos-ai-practice-table-focus-20261208/kuma.json").read_text())
                    width_difference = current_table["clip"][2] - guide["frames"]["tableOuter"]["rect"][2]
                    for frame, reference in (("pre", "preOuter"), ("table", "tableOuter"), ("multiline", "postOuter")):
                        actual = report["frames"][frame]
                        expected = list(guide["frames"][reference]["rect"])
                        expected[2] += width_difference
                        assert all(abs(a - b) < 0.125 for a, b in zip(actual, expected)), (frame, actual, expected)
                    def glyphs(stamp):
                        return [(run["font"], glyph) for run in stamp["runs"] for glyph in run["glyphs"]]

                    for row, reference in ((sent, "sent"), (footer, "reply")):
                        expected_stamp = metadata["rows"][reference]
                        assert row["text"] == expected_stamp["text"], row
                        assert abs(row["baselineY"] - expected_stamp["baselineY"]) < 0.125, row
                        timestamp = report["timestamps"][row["text"]]
                        assert all(run["size"] == expected_stamp["size"] for run in timestamp["runs"]), timestamp
                        assert glyphs(timestamp) == glyphs(expected_stamp), timestamp
                        compare([width for run in timestamp["runs"] for width in run["advances"]],
                                [width for run in expected_stamp["runs"] for width in run["advances"]])
                    windows = json.loads((ROOT / "tests/performance-baselines/macos-ai-turn-geometry-20261208/kuma.json").read_text())
                    compare([next_question["line"][1] - footer_rule["line"][1] - footer_rule["line"][3]], [windows["distanceDip"]])
                    next_sent, next_rule = lines[lines.index(next_question) + 1:lines.index(next_question) + 3]
                    second = windows["secondTurn"]
                    actual = [next_question["line"][1], next_sent["line"][1], next_rule["line"][1] + 8, lines[-1]["used"][1]]
                    expected = [second[key]["rect"][1] for key in ("questionRichTextBox", "sentTime", "answerFrontDivider", "independentTable")]
                    assert all(abs(a - b) < 0.5 for a, b in zip(actual, expected)), (actual, expected)
                print("PASS practice question display, paragraph gap, and two-turn geometry")
        else:
            (run / "practice-focus.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
            if args.practice_ink:
                notebook.with_name("practice-viewport.png").replace(run / "practice-viewport.png")
        if not args.practice_layout and not args.record_practice_focus:
            verify_practice_focus(report, args.practice_focus, args.full_practice_panel, args.practice_status)
            print(f"PASS: practice keyboard focus ({args.practice_focus})")
        return
    warm_math(bridge, env, wide=args.pointers or args.rail_paint)
    if args.mixed_geometry:
        result = subprocess.run([probe, project, notebook, "--mixed-geometry"], env=env, timeout=35,
                                check=True, text=True, stdout=subprocess.PIPE)
        geometry = json.loads(result.stdout)
        (run / "mixed-geometry.json").write_text(json.dumps(geometry, ensure_ascii=False, indent=2) + "\n")
        verify_mixed_geometry(geometry)
        print("PASS: mixed table columns, field and formula placement, and WPF wrap threshold")
        return
    if args.pointers or args.rail_paint:
        options = ["--pointers", "--rail-paint"] if args.rail_paint else ["--pointers"]
        subprocess.run([probe, project, notebook, *options], env=env, timeout=55, check=True)
        return
    if args.measure:
        baseline = build(args.baseline_sources, run / "baseline", baseline=True)
        candidates = [("baseline", baseline, args.baseline_bridge.resolve()), ("candidate", probe, bridge)]
        pairs = []
        for index in range(args.measure + 1):
            pair = {}
            for name, binary, runtime in candidates[::(-1 if index % 2 else 1)]:
                measured = subprocess.run([binary, project, notebook, "--measure"], timeout=45, check=True, text=True,
                                          stdout=subprocess.PIPE, env=dict(env, TEXEED_MAC_BRIDGE=str(runtime)))
                print(index, name, measured.stdout, end="", flush=True)
                pair[name] = json.loads(measured.stdout)
            if index:
                pairs.append(pair)
        (run / "measurements.json").write_text(json.dumps(pairs, indent=2) + "\n")
        return
    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        server.requests = []
        server.notebook = notebook if args.mixed_grading else None
        listener = Thread(target=server.serve_forever, daemon=True)
        listener.start()
        try:
            profile = {"id": "reader-mock", "name": "Reader mock", "baseUrl": f"http://127.0.0.1:{server.server_port}/v1",
                       "model": "fixture", "kind": "responses"}
            result = subprocess.run([bridge], env=env, input=json.dumps({"command": "aiConfigure", "aiProfile": profile,
                                    "activateProfile": True}), check=True, capture_output=True, text=True, timeout=15)
            assert json.loads(result.stdout)["ok"], result.stdout
            command = [probe, project, notebook]
            if args.mixed_grading:
                result = subprocess.run([*command, "--mixed-grading"], env=env, timeout=55, text=True, stdout=subprocess.PIPE)
                if result.stdout:
                    (run / "mixed-grading.json").write_text(result.stdout)
            else:
                result = subprocess.run(command, env=env, timeout=55)
            (run / "payloads.json").write_text(json.dumps(server.requests, ensure_ascii=False, indent=2))
            result.check_returncode()
            if args.mixed_grading:
                assert len(server.requests) == 3 and "再次作答" in json.dumps(server.requests[-1], ensure_ascii=False)
                graded = notebook.with_name("graded-fixture.json")
                resubmitted = notebook.read_bytes()
                try:
                    notebook.write_bytes(graded.read_bytes())
                    cold = subprocess.run([*command, "--mixed-grading-cold"], env=env, timeout=35, text=True,
                                          stdout=subprocess.PIPE, check=True)
                    (run / "cold-grading.json").write_text(cold.stdout)
                finally:
                    notebook.write_bytes(resubmitted)
                if not args.record_grading:
                    verify_mixed_grading(json.loads(result.stdout), json.loads(cold.stdout), matching_symbol.is_file())
                print("PASS: real submission, grading, answer edit and resubmission in mixed practice tables")
            else:
                assert len(server.requests) == 1 and "持续保存的练习答案" in json.dumps(server.requests, ensure_ascii=False)
        finally:
            server.shutdown()
            listener.join()


if __name__ == "__main__":
    main()
