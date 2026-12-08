#!/usr/bin/env python3
"""Run native process disclosures with persisted WPF-compatible turns and an actual bridge stream."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
from threading import Thread
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T23:59:55+08:00"
SYNTHETIC_KEY = "magpie-texeed"
PREFACE = "过程之前的定位文字"
TAIL = "过程记录之后的原文"
TOOL_TEXT = "行内可见的测试工具数据"
CASCADE = ROOT / "prototypes/ai-chat-v02/fonts/CascadiaMono.ttf"
KUMA_LAYOUT = ROOT / "tests/performance-baselines/macos-ai-activity-detail-20261208/kuma.json"
MARKUP = (
    "编译校对正文，**强调同栏**与普通文字，`inline_probe_23`。\n\n"
    "编第二短行。\n\n"
    "[普通链接](https://example.invalid/reference)。\n\n"
    "| 答案项目 | **表内强调** |\n"
    "| --- | --- |\n"
    "| 样式校验 | `table_literal_23` |\n\n"
    "```tex\n"
    "fence_first_23 = **照录** | 原样\n"
    "x\n"
    "fence_last_23 = $fenced_literal_23$\n"
    "```\n\n"
    "围栏之后还是普通正文。"
)


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.server.received.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        if len(self.server.received) == 1:
            arguments = json.dumps({"file": "fixture.tex", "start_line": 1, "line_count": 2})
            item = {"type": "function_call", "name": "read_source", "id": "call-item", "call_id": "tool-read",
                    "arguments": arguments}
        else:
            time.sleep(0.7)
            item = {"type": "message", "role": "assistant", "content": [
                {"type": "output_text", "text": "这轮已经完成。" +
                 (r" 验证公式 $x^2$。" if self.server.real_math else "")}]}
        frame = {"type": "response.completed", "response": {"output": [item]}}
        body = ("data: " + json.dumps(frame, ensure_ascii=False) + "\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def seed(project, core, *, layout=False):
    def segment(identity, kind, text, details="", stamp=STAMP):
        return {"Id": identity, "Kind": kind, "Text": text, "Details": details, "CreatedAt": stamp}

    def turn(identity, question, answer, segments=None):
        return {"Id": identity, "Question": question, "Prompt": question, "Answer": answer,
                "CreatedAt": STAMP, "SentAt": STAMP, "AnsweredAt": "2026-12-06T00:00:18+08:00",
                "Segments": segments or [segment("answer", "final", answer)]}

    before = turn("before", "前一轮", "\n\n".join(f"{PREFACE} {i}。" for i in range(23)))
    final = "第一行正文。\n正文末行：系数直接相乘。"
    details = [
        segment("request", "activity", "已发送"),
        segment("request-state-old", "activity", "过程里不应出现的连接记录"),
        segment("read", "activity", "已读取源码 · main.tex", "main.tex:1\n\\documentclass{article}"),
        segment("compile", "activity", "编译成功，PDF 预览已更新。", stamp="2026-12-05T23:59:59+08:00"),
        segment("equal", "activity", "保存成功", "保存成功", stamp="2026-12-06T00:00:01+08:00"),
        segment("notes", "text", "正文之前的处理说明。"),
        segment("long", "activity", "已读取完整诊断", "\n".join("W" * 230 + f"诊断第 {n} 行" for n in range(1, 40))),
        segment("final", "final", final),
        segment("math-proofread", "activity", "公式排版检查通过 · 2 个不同公式", stamp="2026-12-06T00:00:12+08:00"),
        segment("different-zone", "activity", "不同区时记录", stamp="2026-12-06T01:00:16+09:00"),
    ]
    source = turn("reference", "检查公式排版", final, details)
    markup = turn("markup", "混合版面检查", MARKUP)
    next_turn = turn("tail", "继续阅读", "\n\n".join(f"{TAIL} {i}。" for i in range(30)))
    book = {"ActiveConversationId": "root", "Conversations": [
        {"Id": "root", "Title": "过程记录测试", "Draft": "保留原草稿", "Permission": 0,
         "Turns": [before, source, markup, next_turn]}]}
    if layout:
        sent = "2026-12-08T10:00:00+08:00"
        stamp = "2026-12-08T10:00:02+08:00"
        content = "\n".join(["x" * 180] + [f"记录 {i:02d}" for i in range(2, 25)])
        segments = [segment("equal", "activity", "正在检查项目", "正在检查项目", stamp),
                    segment("short", "activity", "正在读取文件", "第一行 detail 01\n第二行 detail 02", stamp),
                    segment("long", "activity", "正在核对输出", content, stamp),
                    segment("final", "final", final, stamp=stamp)]
        first = turn("reference", "检查过程", final, segments)
        first.update(CreatedAt=sent, SentAt=sent, AnsweredAt="2026-12-08T10:00:04+08:00")
        book["Conversations"][0]["Turns"] = [first, next_turn]
    project_hash = sha256(str(project).upper().encode()).hexdigest().upper()
    store = core / "ai/projects" / (project_hash + ".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps(book, ensure_ascii=False))
    (project / "fixture.tex").write_text(TOOL_TEXT + "\n" + SYNTHETIC_KEY)
    return store


def verify_layout(actual, has_yahei):
    reference = json.loads(KUMA_LAYOUT.read_text())["samples"][actual["scenario"]]

    def close(got, expected, label, tolerance=0.5):
        assert len(got) == len(expected) and all(
            abs(a - b) <= tolerance for a, b in zip(got, expected)), (label, got, expected)

    for summary, row in zip(actual["summaries"], reference["rows"]):
        x, y, _, height = row["summary"]
        close([summary["x"], summary["line"][1], summary["line"][3], summary["baseline"]],
              [x, y, height, row["summaryBaseline"]], "caption")
    for index, (detail, row) in enumerate(zip(actual["disclosures"], reference["rows"])):
        close(detail["surface"], row["surface"], "surface")
        close(detail["time"], row["time"], "timestamp")
        assert detail["corner"] == row["corner"]
        assert [round(channel * 255) for channel in detail["background"]] == [
            int(row["background"][i:i + 2], 16) for i in (3, 5, 7)]
        if index == 0:
            assert "code" not in detail
            continue
        for key in ("code", "viewport", "horizontal", "vertical"):
            if row[key] is None:
                assert key not in detail, (key, detail)
            else:
                close(detail[key], row[key], key)
        x, y, width, height = row["gutter"]
        close(detail["gutter"], [x, y, width + 13, height], "line number lane")
        close(detail["glyphStart"][:2], row["glyphBaseline"], "code baseline")
        assert len(detail["numbers"]) == len(row["numbers"])
        for number, expected in zip(detail["numbers"], row["numbers"]):
            close(number[:2], expected, "line number baseline")
        if index == 2:
            close(detail["extent"], row["extent"], "long content extent")
            assert detail["glyphFont"] == "CascadiaMono-Regular_Light", detail
        elif has_yahei:
            assert detail["glyphFont"] == "MicrosoftYaHeiUILight", detail
    close([actual["horizontalOffset"]], [48], "horizontal wheel")
    for index, (step, expected) in enumerate(zip(actual["wheels"], reference["wheels"])):
        close([step["inner"], step["outer"]], [expected["inner"], expected["outer"]], "vertical wheel")
        if index > 0:
            close([step["height"]], [expected["visibleHeight"]], "viewport after reflow")
        assert not step["horizontal"] and step["horizontalOffset"] == 0, step
    close([actual["shortWheel"]["inner"], actual["shortWheel"]["outer"]],
          [reference["shortWheel"]["inner"], reference["shortWheel"]["outer"]], "short detail wheel")
    assert actual["retainedOnReturn"], actual["returnPositions"]
    for position, key in zip(actual["returnPositions"], ("positionsBefore", "positionsAfter")):
        close(position, reference["transitions"][0][key], "retained tab viewport")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--real-math", action="store_true")
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--previous-typography", action="store_true",
                        help="record the installed build's typography differences without expecting the fix")
    parser.add_argument("--output", default=ROOT / "artifacts/process-records/native", type=Path)
    parser.add_argument("--activity-layout", choices=["780-dark", "780-light", "430-dark", "430-light"])
    parser.add_argument("--activity-keyboard", action="store_true", help="exercise the process detail focus sequence")
    parser.add_argument("--record-keyboard", action="store_true", help="record six Tab keys for a paired comparison")
    parser.add_argument("--record-layout", action="store_true", help="record historical builds for comparison")
    parser.add_argument("--binary", type=Path)
    args = parser.parse_args()
    if args.activity_keyboard and not args.activity_layout:
        parser.error("--activity-keyboard requires --activity-layout")
    if args.record_keyboard and not args.activity_keyboard:
        parser.error("--record-keyboard requires --activity-keyboard")
    args.output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", evidence, flush=True)
    root, core, home = (evidence / item for item in ("Project", "Core", "Home"))
    root.mkdir()
    home.mkdir()
    font_dir = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
    light_face = font_dir / "msyhl.ttc"
    if light_face.is_file():
        private_fonts = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
        private_fonts.mkdir(parents=True)
        (private_fonts / light_face.name).symlink_to(light_face)
    store = seed(root, core, layout=bool(args.activity_layout))
    bridge = args.bridge.resolve()
    if not bridge.is_file():
        parser.error(f"bridge executable does not exist: {bridge}")
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home))
    if args.previous_typography:
        env["TEXEED_PROCESS_PREVIOUS_TYPOGRAPHY"] = "1"

    def call(request):
        result = subprocess.run([bridge], text=True, input=json.dumps(request), capture_output=True, check=True, env=env,
                                timeout=25)
        response = json.loads(result.stdout)
        assert response["ok"], response
        return response["result"]

    build = runpy.run_path(str(HERE.parent / "ai_reader_interactions_native/run.py"))["build"]
    build.__globals__["HERE"] = HERE
    if args.activity_layout:
        probe = args.binary or build(args.sources.resolve(), evidence, extra_fonts=(CASCADE,))
        mode = ["--activity-keyboard"] if args.activity_keyboard else []
        if args.record_keyboard:
            mode.append("--record-keyboard")
        result = subprocess.run([probe, root, store, *mode, "--activity-layout", args.activity_layout],
                                env=env, capture_output=True, text=True, timeout=35)
        (evidence / "native.log").write_text(result.stderr)
        if result.returncode:
            print(result.stderr, end="")
            result.check_returncode()
        report = json.loads(result.stdout)
        filename = "activity-keyboard.json" if args.activity_keyboard else "activity-layout.json"
        (evidence / filename).write_text(json.dumps(report, ensure_ascii=False, indent=2))
        if args.activity_keyboard and not args.record_keyboard:
            print(f"PASS WPF activity keyboard sequence in {args.activity_layout}")
        elif not args.activity_keyboard and not args.record_layout:
            verify_layout(report, light_face.is_file())
            print(f"PASS WPF geometry and wheel routing in {args.activity_layout}")
        return

    request = {"root": str(root), "conversationId": "root", "preserveActiveConversation": True}
    snapshot = call({"command": "aiNotebook", **request})
    records = snapshot["conversations"][0]["turns"][1]["activities"]
    assert [r["id"] for r in records] == ["read", "compile", "equal", "long", "math-proofread", "different-zone"], records
    assert records[0]["displayTime"] == "23:59:55" and records[0]["hasDetails"] and records[0]["beforeSegmentId"] == "notes"
    assert not records[1]["hasDetails"] and not records[2]["hasDetails"] and records[2]["displayTime"] == "+1d 00:00:01"
    assert records[4]["beforeSegmentId"] is None and records[4]["displayTime"] == "+1d 00:00:12"
    assert records[5]["displayTime"] == "2026-12-06 (+9) 01:00:16"
    assert "\\documentclass" not in json.dumps(snapshot, ensure_ascii=False)
    activity = call({"command": "aiActivityRead", "turnId": "reference", "activityId": "read", **request})
    assert activity["details"] == "main.tex:1\n\\documentclass{article}"
    print("PASS original segment order, transient status filtering, timestamps and lazy archived details", flush=True)

    probe = args.binary or build(args.sources.resolve(), evidence)
    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        server.received = []
        server.real_math = args.real_math
        if args.real_math:
            env["TEXEED_PROCESS_REAL_MATH"] = "1"
        listener = Thread(target=server.serve_forever, daemon=True)
        listener.start()
        try:
            call({"command": "aiConfigure", "activateProfile": True, "aiProfile": {
                "id": "process-fixture", "name": "Process mock", "kind": "magpie", "model": "fixture", "baseUrl": f"http://127.0.0.1:{server.server_port}/v1"
            }})
            result = subprocess.run([probe, root, store], env=env, capture_output=True, text=True, timeout=75)
            (evidence / "native.log").write_text(result.stdout + result.stderr)
            print(result.stdout + result.stderr, end="")
            result.check_returncode()
            assert len(server.received) == 2
            turns = json.loads(store.read_text())["Conversations"][0]["Turns"]
            segments = turns[-1]["Segments"]
            assert any(TOOL_TEXT in segment["Details"] and "[已隐藏凭据]" in segment["Details"] for segment in segments)
            assert SYNTHETIC_KEY not in json.dumps(turns, ensure_ascii=False)
            if args.real_math:
                assert segments[-1]["Text"] == "公式排版检查通过 · 1 个不同公式", segments
        finally:
            server.shutdown()
            listener.join()


if __name__ == "__main__":
    main()
