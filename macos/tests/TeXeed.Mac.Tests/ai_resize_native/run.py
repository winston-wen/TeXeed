#!/usr/bin/env python3
"""Drive matching WPF and AppKit width/selection geometry from a shared fixture."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
from threading import Thread
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
ROOT_PROMPT = "请解释长行内公式并附宽表。"
CHILD_PROMPT = "为什么加法式能在这里续排？"
CHILD_ANSWER = "这个选区仍是一条完整公式。"
COMMENT = "为什么折行？"
SUM = "$z=A_1+A_2+A_3+A_4+A_5+A_6+A_7+A_8+A_9$"
ANSWER = (HERE / "conversation.md").read_text().rstrip("\n")


class Provider(BaseHTTPRequestHandler):
    records = []

    def log_message(self, *_):
        pass

    def do_POST(self):
        if self.path != "/v1/responses":
            self.send_error(404)
            return
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        raw = json.dumps(payload, ensure_ascii=False)
        if CHILD_PROMPT in raw:
            action, answer = "child", CHILD_ANSWER
        elif COMMENT in raw:
            action, answer = "comment", "整条公式批注已收到。"
        elif ROOT_PROMPT in raw:
            action, answer = "root", ANSWER
        else:
            self.send_error(422)
            return
        self.records.append((action, payload))
        item = {"id": f"message-{len(self.records)}", "type": "message", "role": "assistant",
                "content": [{"type": "output_text", "text": answer}]}
        completed = {"type": "response.completed",
                     "response": {"id": f"response-{len(self.records)}", "status": "completed", "output": [item]}}
        encoded = ("data: " + json.dumps(completed, ensure_ascii=False) + "\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--source-dir", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--probe-binary", type=Path)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-ai-resize")
    parser.add_argument("--middle", type=float, help="override the computed intermediate native-window width")
    parser.add_argument("--matched-reader-widths", action="store_true", help="measure effective text widths 922/510/282/922")
    parser.add_argument("--appearance", choices=("dark", "light"), default="dark")
    parser.add_argument("--baseline", action="store_true", help="record geometry of the previous non-wrapping app")
    parser.add_argument("--measure", action="store_true", help="only run repeatable width measurements")
    parser.add_argument("--table-wheel", action="store_true", help="test mixed-axis AppKit gestures over the wide table")
    parser.add_argument("--allow-old-table-wheel", action="store_true", help="record routing from a previous release")
    args = parser.parse_args()
    Provider.records.clear()
    resources = args.app.resolve() / "Contents/Resources"
    bridge = args.bridge.resolve() if args.bridge else resources / "Runtime/TeXeed.Mac.Bridge"
    if not bridge.is_file():
        parser.error(f"Missing compiled bridge: {bridge}")
    output = args.output.resolve() / f"run-{time.time_ns()}"
    probe = output / "TeXeedResizeProbe.app"
    binary = probe / "Contents/MacOS/TeXeedResizeProbe"
    binary.parent.mkdir(parents=True)
    fonts = resources / "Assets/Fonts"
    if not fonts.is_dir() and not args.baseline:
        fonts = REPO / "src/TeXeed.App/Assets/Fonts"
    if fonts.is_dir():
        shutil.copytree(fonts, probe / "Contents/Resources/Assets/Fonts")
    if args.probe_binary:
        shutil.copy2(args.probe_binary, binary)
    else:
        source = output / "source"
        source.mkdir()
        for original in args.source_dir.glob("*.swift"):
            if original.name != "AppDelegate.swift":
                shutil.copy2(original, source / original.name)
        if args.table_wheel:
            reader = source / "AIWorkspaceView.swift"
            original = reader.read_text()
            start = "private let reading = NSScrollView()"
            assert original.count(start) == 1
            reader.write_text(original.replace(start, "private let reading = ResizeWheelProbeOuter()"))
        swift = sorted(source.glob("*.swift"))
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *map(str, swift),
                        str(HERE / "Probe.swift"), "-o", str(binary),
                        *(["-D", "TEXEED_RESIZE_BASELINE"] if args.baseline else [])], check=True)
    (probe / "Contents/Info.plist").write_text(
        """<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.texeed.local.resize-probe</string>
<key>CFBundleExecutable</key><string>TeXeedResizeProbe</string>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>""")
    project = output / "project"
    project.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nResize\n\\end{document}\n")
    server = ThreadingHTTPServer(("127.0.0.1", 0), Provider)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    env = dict(os.environ, TEXEED_MAC_BRIDGE=str(bridge), TEXEED_HOME=str(output / "core"),
               TEXEED_RESIZE_MIDDLE="" if args.middle is None else str(args.middle),
               TEXEED_RESIZE_MATCHED_READER_WIDTHS="1" if args.matched_reader_widths else "0",
               TEXEED_RESIZE_APPEARANCE=args.appearance)

    def request(**fields):
        response = json.loads(subprocess.check_output([bridge], input=json.dumps(fields).encode(), env=env))
        assert response["ok"], response
        return response["result"]

    def run(*switches):
        subprocess.run([binary, str(project), parent, *switches], env=env, timeout=135, check=True)

    try:
        request(command="aiConfigure", aiProfile={
            "id": "resize-fixture", "name": "Local resize model", "baseUrl": f"http://127.0.0.1:{server.server_port}/v1",
            "model": "fixture", "reasoningEffort": "", "kind": "responses"}, activateProfile=True)
        parent = request(command="aiNotebook", root=str(project))["activeConversationId"]
        request(command="aiPermission", root=str(project), conversationId=parent, permission="fullAccess")
        if args.table_wheel:
            mode = ["--allow-old-table-wheel"] if args.allow_old_table_wheel else []
            run("--table-wheel", *mode)
            assert [name for name, _ in Provider.records] == ["root"]
            return
        run(*(["--baseline"] if args.baseline else ["--measure"] if args.measure else []))
        if args.baseline or args.measure:
            return
        assert [name for name, _ in Provider.records] == ["root", "comment", "child"]
        for action, payload in Provider.records[1:]:
            wire = json.dumps(payload, ensure_ascii=False).replace("\\\\", "\\")
            assert SUM in wire, f"{action} lost the full formula"
        run("--reopen")
        print("PASS matching fixture, native resize/copy/annotation/branch/return and fresh-process persistence")
    finally:
        (output / "requests.json").write_text(json.dumps(Provider.records, ensure_ascii=False, indent=2))
        server.shutdown()
        worker.join()
        server.server_close()
        print("Evidence:", output, flush=True)


if __name__ == "__main__":
    main()
