#!/usr/bin/env python3
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
from threading import Thread
import time

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[2]
ANSWER = r"""看 $x^2$ 和下面的推导。

\[\frac{a}{b}=c\tag{1}\label{eq:ratio}\]

| 项目 | 值 |
| --- | --- |
| 比例 | $a/b$ |

见 \eqref{eq:ratio}。"""
ROOT_PROMPT = "请说明分式约分，并给我公式和表格。"
CHILD_PROMPT = "分式消去条件是什么？"
CHILD_ANSWER = "分母 b 不能为零。"
TARGET_EDIT = "请改写第 1 轮：把公式右边改为 d，表格中「比例」改为「比值」，保留公式标签和原有引用。"

class Model(BaseHTTPRequestHandler):
    records = []
    edits = []
    children = []
    comments = []

    def log_message(self, *_):
        pass

    def data(self, payload, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
        self.wfile.flush()

    def do_GET(self):
        if self.path == "/v1/models":
            self.data(b'{"data":[{"id":"fixture","name":"Local rich AI probe"}]}', "application/json")
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path != "/v1/responses":
            self.send_error(404)
            return
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.records.append(request)
        raw = json.dumps(request, ensure_ascii=False)
        messages = request.get("input") or []
        revision = None
        for message in messages[:1]:
            try:
                revision = json.loads(message["content"])
            except (KeyError, TypeError, ValueError):
                pass
        if revision and revision.get("target") and revision.get("rows"):
            self.edits.append(revision)
            if not any(TARGET_EDIT in str(revision.get(key, "")) for key in ("instruction", "clarificationReply")):
                self.send_error(422, "Unexpected model-revision fixture instruction")
                return
            changes = []
            for row in revision["rows"]:
                old, new = (None, None)
                if row["kind"] == "formula" and "=c" in row["text"]:
                    old, new = "=c", "=d"
                if row["kind"] == "table" and "比例" in row["text"]:
                    old, new = "比例", "比值"
                if old is None:
                    continue
                parts = []
                for part in row["parts"]:
                    value = part["value"]
                    if part["kind"] == "text":
                        value = value.replace(old, new)
                    parts.append({"kind": part["kind"], "value": value})
                if not any(new in part["value"] for part in parts if part["kind"] == "text"):
                    self.send_error(422, "Fixture replacement text was lost in protected parts")
                    return
                changes.append({"row": row["id"], "position": "replace",
                                "paragraphs": [{"level": row["level"], "parts": parts}]})
            if len(changes) != 2:
                self.send_error(422, "Response draft is missing the table or display formula")
                return
            answer = json.dumps({"target": revision["target"], "version": revision["version"],
                                 "changes": changes, "clarification": None}, ensure_ascii=False)
        elif CHILD_PROMPT in raw:
            self.children.append(raw)
            answer = CHILD_ANSWER
        elif "为什么？" in raw:
            self.comments.append(raw)
            answer = "我已收到这条公式批注。"
        elif ROOT_PROMPT in raw:
            answer = ANSWER
        else:
            self.send_error(422, "Unexpected local-probe request")
            return
        message = {
            "id": f"probe-message-{len(self.records)}", "type": "message", "role": "assistant",
            "content": [{"type": "output_text", "text": answer}],
        }
        events = [
            {"type": "response.output_item.added", "output_index": 0, "item": dict(message, content=[])},
            {"type": "response.output_text.delta", "output_index": 0, "item_id": message["id"], "delta": answer},
            {"type": "response.output_item.done", "output_index": 0, "item": message},
            {"type": "response.completed",
             "response": {"id": f"local-probe-{len(self.records)}", "status": "completed", "output": [message]}},
        ]
        data = "".join("data: " + json.dumps(event, ensure_ascii=False) + "\n\n" for event in events).encode()
        self.data(data, "text/event-stream")

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, default=ROOT / "artifacts/macos/TeXeed.app")
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--skip-reopen", action="store_true")
    parser.add_argument("--require-rich-source", action="store_true")
    parser.add_argument("--require-context-menu", action="store_true")
    parser.add_argument("--probe-binary", type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/native-ai-rich-parity")
    parser.add_argument("--first-render-only", action="store_true")
    parser.add_argument("--expect-plain", action="store_true")
    parser.add_argument("--source-dir", type=Path, default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac")
    args = parser.parse_args()
    resources = args.app.resolve() / "Contents/Resources"
    bridge = args.bridge.resolve() if args.bridge else resources / "Runtime/TeXeed.Mac.Bridge"
    assert bridge.is_file(), bridge
    workspace = args.output.resolve() / f"run-{time.time_ns()}"
    work_app = workspace / "TeXeedRichProbe.app"
    executable = work_app / "Contents/MacOS/TeXeedRichProbe"
    executable.parent.mkdir(parents=True)
    if args.probe_binary:
        shutil.copy2(args.probe_binary, executable)
    else:
        source = args.source_dir.resolve()
        snapshot = workspace / "source"
        snapshot.mkdir()
        for file in sorted(source.glob("*.swift")):
            if file.name != "AppDelegate.swift":
                shutil.copy2(file, snapshot / file.name)
        swift = sorted(snapshot.glob("*.swift"))
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *map(str, swift),
                        str(SOURCE / "Probe.swift"), "-o", str(executable)], check=True)
    probe_resources = work_app / "Contents/Resources"
    probe_resources.mkdir()
    for child in resources.iterdir():
        if child.name == "Runtime":
            continue
        (probe_resources / child.name).symlink_to(child)
    (work_app / "Contents/Info.plist").write_text("""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.texeed.local.rich-probe</string>
<key>CFBundleExecutable</key><string>TeXeedRichProbe</string>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>""")
    project = workspace / "project"
    project.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nProbe\n\\end{document}\n")
    server = ThreadingHTTPServer(("127.0.0.1", 0), Model)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    env = dict(os.environ, TEXEED_MAC_BRIDGE=str(bridge), TEXEED_HOME=str(workspace / "core-home"),
               TEXEED_TEST_RICH_SOURCE="1" if args.require_rich_source else "0",
               TEXEED_TEST_CONTEXT_MENU="1" if args.require_context_menu else "0")
    def request(**payload):
        result = json.loads(subprocess.check_output([bridge], input=json.dumps(payload).encode(), env=env))
        assert result["ok"], result
        return result["result"]
    try:
        request(command="aiConfigure", aiProfile={"id":"rich-ai-probe", "name":"Local rich AI probe",
                "baseUrl":f"http://127.0.0.1:{server.server_port}/v1", "model":"fixture",
                "reasoningEffort":"", "kind":"responses"}, activateProfile=True)
        notebook = request(command="aiNotebook", root=str(project))
        main = notebook["activeConversationId"]
        request(command="aiPermission", root=str(project), conversationId=main, permission="fullAccess")
        switches = (["--first-render-only"] if args.first_render_only else []) + (["--expect-plain"] if args.expect_plain else [])
        subprocess.run([executable, str(project), main, *switches], env=env, timeout=100, check=True)
        if args.first_render_only:
            return
        assert len(Model.comments) == 1 and "为什么？" in Model.comments[0], "Expected the independent parent comment request"
        assert len(Model.children) == 1, "Expected one real child model request"
        assert r"\frac{a}{b}=c" in Model.comments[0].replace("\\\\", "\\"), "Missing formula in comment request"
        assert ROOT_PROMPT in Model.children[0], "Missing parent context"
        assert r"\frac{a}{b}=c" in Model.children[0].replace("\\\\", "\\"), "Missing captured formula"
        assert len(Model.edits) == 1, f"Expected one real model revision request, got {len(Model.edits)}"
        rows = Model.edits[0]["rows"]
        assert any("x^3" in row["text"] for row in rows), "User edit was not committed before model revision"
        if not args.skip_reopen:
            subprocess.run([executable, str(project), main, "--reopen"], env=env, timeout=60, check=True)
        print("PASS loopback parent comment, parent context, original quoted formula and revision after user edit", flush=True)
    finally:
        (workspace / "requests.json").write_text(json.dumps(Model.records, ensure_ascii=False, indent=2))
        server.shutdown()
        thread.join()
        server.server_close()
        print(f"Evidence: {workspace}", flush=True)

if __name__ == "__main__":
    main()
