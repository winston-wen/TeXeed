"""Run the native macOS practice, confirmation, and same-turn retry regression."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from threading import Thread

repository = Path(__file__).resolve().parents[3]
bundled_bridge = repository / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
question = (
    "请确认后继续。\n\n"
    "| 控件 | 值 |\n| --- | --- |\n| 回答 | {{text:answer}} |\n\n"
    "{{radio:path:derive:看推导}} {{radio:path:example:看例子}} {{checkbox:accept:勾选确认}}"
)
timestamp = "2026-12-05T02:00:00Z"


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.payloads.append(payload)
        step = len(self.server.payloads)
        if step == 1:
            self.send_error(400, "retry fixture")
            return
        if step == 2:
            items = [dict(type="function_call", id="wait", call_id="wait", name="await_user_input", arguments="{}")]
        else:
            text = "再解释一次。\n\n{{textarea:explain}}" if step == 3 else "已完成原轮。"
            items = [dict(type="message", role="assistant", content=[dict(type="output_text", text=text)])]
        frame = dict(type="response.completed", response=dict(output=items))
        body = ("data: " + json.dumps(frame, ensure_ascii=False) + "\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def build_probe(sandbox):
    sources = sandbox / "swift"
    sources.mkdir()
    mac = repository / "src/TeXeed.Mac/Sources/TeXeedMac"
    files = sorted(path for path in mac.glob("*.swift") if path.name not in {"AppDelegate.swift", "main.swift"})
    frozen = [shutil.copy(path, sources / path.name) for path in files]
    test = Path(__file__).with_name("Probe.swift")
    binary = sandbox / "TeXeedPracticeProbe"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *map(str, frozen),
                    str(test), "-o", str(binary)], cwd=repository, check=True)
    return binary


def seed_notebook(project, home):
    projects = home / "ai" / "projects"
    projects.mkdir(parents=True)
    name = sha256(str(project).upper().encode()).hexdigest().upper() + ".json"
    notebook = projects / name
    segment = dict(Id="first-question", Kind="final", Text=question, CreatedAt=timestamp)
    turn = dict(Id="original-turn", Question="原题", Answer=question, Prompt="原题", CreatedAt=timestamp,
                SentAt=timestamp, Incomplete=False, EndReason="input", PendingInputSegmentIds=[segment["Id"]],
                Segments=[segment], texeedFormProtocolVersion=1)
    conversation = dict(Id="exercise", Title="练习", Permission=2, Draft="保留下一条问题草稿", Turns=[turn])
    notebook.write_text(json.dumps(dict(ActiveConversationId="exercise", Conversations=[conversation]), ensure_ascii=False))
    return notebook


def configure(bridge, env, port):
    profile = dict(id="practice", name="Practice mock", baseUrl=f"http://127.0.0.1:{port}/v1",
                   model="fixture", reasoningEffort="", kind="responses")
    request = dict(command="aiConfigure", aiProfile=profile, activateProfile=True)
    result = subprocess.run([str(bridge)], input=json.dumps(request), env=env, capture_output=True,
                            text=True, timeout=15, check=True)
    assert json.loads(result.stdout)["ok"], result.stdout


def check(bridge, sandbox):
    binary = build_probe(sandbox)
    project = sandbox / "project"
    project.mkdir()
    home = sandbox / "home"
    notebook = seed_notebook(project, home)
    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        server.payloads = []
        listener = Thread(target=server.serve_forever, daemon=True)
        listener.start()
        try:
            env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
            configure(bridge, env, server.server_port)
            process = subprocess.run([str(binary), str(project)], env=env, capture_output=True, text=True, timeout=45)
            print(process.stdout, end="")
            print(process.stderr, end="", file=sys.stderr)
            assert process.returncode == 0, process.returncode
            stored = json.loads(notebook.read_text())["Conversations"][0]["Turns"]
            assert len(stored) == 1 and stored[0]["Id"] == "original-turn"
            replies = stored[0]["InputReplies"]
            assert len(replies) == 2
            assert replies[0]["Values"] == {"text:answer": "首次确认文本", "radio:path": "example", "checkbox:accept": "true"}
            assert replies[1]["Values"] == {"textarea:explain": "后续确认文本\n第二行"}
            assert len(server.payloads) == 4 and server.payloads[2].get("tool_choice") == "none"
        finally:
            server.shutdown()
            listener.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", nargs="?", type=Path, default=bundled_bridge,
                        help="compiled executable bridge (defaults to the bundle)")
    bridge = parser.parse_args().bridge.resolve()
    if not os.access(bridge, os.X_OK):
        parser.error("the AppKit probe requires an executable native bridge")
    with tempfile.TemporaryDirectory(prefix="texeed-native-practice-") as temporary:
        check(bridge, Path(temporary).resolve())


if __name__ == "__main__":
    main()
