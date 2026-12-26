"""Verify live-source project edits and write boundaries through a local model and host mailbox."""

import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from threading import Thread
import json
import os
import re
import subprocess
import tempfile

from loopback_server import LoopbackServer

repository = Path(__file__).resolve().parents[2]
bundled_bridge = repository / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"


def bridge_command(executable):
    command = [str(executable.resolve())]
    if executable.suffix == ".dll":
        command.insert(0, os.environ.get("DOTNET", "dotnet"))
    return command


tex = "\\documentclass{article}\r\n\\begin{document}\r\n原有\r\n\\end{document}\r\n"
created = "\\section{Tool-created section}\n"
prompt = "把 main.tex 中唯一的原有改成模型修改，保存，并新建 chapters/new.tex。"

def encode(value):
    return json.dumps(value, ensure_ascii=False).encode()

def mock_call(identity, name, args):
    return dict(type="function_call", id=identity, call_id=identity, name="project."+name,
                arguments=json.dumps(args, ensure_ascii=False))

def output_values(payload):
    return {item["call_id"]:item["output"] for item in payload["input"] if item.get("type") == "function_call_output"}

class Plan:
    def __init__(self, mode):
        self.mode = mode
        self.payloads = []

    def response(self, payload):
        index = len(self.payloads)
        self.payloads.append(payload)
        instructions = payload["instructions"]
        assert "不要添加一个包裹全文的统一一级标题" in instructions
        if self.mode == "readonly":
            assert "当前项目访问为只读" in instructions and "精确编辑" not in instructions
        else:
            assert all(marker in instructions for marker in ("先认识项目，再修改", "精确编辑", "compile_project"))
        tools = next(item["tools"] for item in payload["tools"] if item["name"] == "project")
        names = {item["name"] for item in tools}
        assert ("shell" in names) == ("macOS PowerShell" in instructions), (names, instructions)
        assert {"ask_user","list_files","list_directory","search_source","read_source"} <= names
        outputs = output_values(payload)
        if self.mode == "readonly":
            assert names == {"ask_user","list_files","list_directory","search_source","read_source"}, names
            if index == 0:
                return [mock_call("forbidden", "replace_source",
                    dict(file="main.tex", expected_sha256="", old_text="原有", new_text="越权覆盖")),
                    mock_call("no-compile", "compile_project", dict(entry_file=""))]
            assert "权限" in outputs["forbidden"] and "权限" in outputs["no-compile"], outputs
            return self.finish()
        assert {"replace_source","create_source","save_project","compile_project"} <= names, (index, names, payload["input"][:2])
        if self.mode == "markdown":
            if index == 0:
                assert "draft.md" in str(payload["input"])
                return [mock_call("read", "read_source", dict(file="draft.md", start_line=1, line_count=20))]
            digest = re.search(r"SHA256=([A-F0-9]+)", outputs["read"])[1]
            def edit(token, old, new, version=digest):
                return mock_call(token, "replace_source", dict(file="draft.md", expected_sha256=version, old_text=old, new_text=new))
            if index == 1:
                return [edit("fence", "原有", "```swift\n未结束"), edit("math", "原有", r"$\notARealMacro{x}$"),
                        edit("first", "原有", "模型修改"), edit("again", "模型修改", "再次写入", "")]
            assert all("未写入" in outputs[k] for k in ("fence", "math")), outputs
            assert all("已修改 draft.md" in outputs[k] and "save_project" in outputs[k] for k in ("first", "again")), outputs
            if index == 2:
                return [mock_call("save", "save_project", {})]
            assert index == 3 and "已保存" in outputs["save"], outputs
            return self.finish()
        if index == 0:
            return [mock_call("read", "read_source", dict(file="main.tex", start_line=1, line_count=20))]
        if index == 1:
            assert "用户草稿" in outputs["read"] and "SHA256=" in outputs["read"], outputs
            source_hash = re.search(r"SHA256=([A-F0-9]+)", outputs["read"])[1]
            return [
                mock_call("stale", "replace_source", dict(file="main.tex", expected_sha256="STALE", old_text="原有", new_text="禁止覆盖")),
                mock_call("escape", "create_source", dict(file="../outside.tex", content="禁止写入")),
                mock_call("link", "create_source", dict(file="linked/evil.tex", content="禁止写入")),
                mock_call("replace", "replace_source", dict(file="main.tex", expected_sha256=source_hash, old_text="原有", new_text="模型修改")),
                mock_call("create", "create_source", dict(file="chapters/new.tex", content=created)),
                mock_call("existing", "create_source", dict(file="chapters/new.tex", content="禁止覆盖")),
            ]
        if index == 2:
            assert "已改变" in outputs["stale"] and "相对源码路径" in outputs["escape"]
            assert "符号链接" in outputs["link"] and "目标已经存在" in outputs["existing"]
            assert "已修改 main.tex" in outputs["replace"] and "已创建 chapters/new.tex" in outputs["create"]
            return [mock_call("save", "save_project", {})]
        assert "已保存" in outputs["save"], outputs
        if index == 3:
            return [mock_call("compile", "compile_project", dict(entry_file=""))]
        assert "编译成功" in outputs["compile"], outputs
        return self.finish()

    def finish(self):
        return [dict(type="message", role="assistant", content=[dict(type="output_text", text="项目工具核验完成。")])]

@contextmanager
def server_for(plan):
    errors = []
    class Model(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass
        def do_POST(self):
            try:
                payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                data = b"data: " + encode(dict(type="response.completed", response=dict(output=plan.response(payload)))) + b"\n\n"
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            except Exception as error:
                errors.append(error)
                self.send_error(400)
    with LoopbackServer(Model) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            worker.join()
            if errors:
                raise errors[0]

def run(bridge, mode, permission):
    with tempfile.TemporaryDirectory(prefix="texeed-project-real-") as folder:
        sandbox = Path(folder).resolve()
        root, home, outside = sandbox/"source", sandbox/"home", sandbox/"outside"
        root.mkdir()
        outside.mkdir()
        target = root/("draft.md" if mode == "markdown" else "main.tex")
        raw = "# 文稿\r\n原有\r\n" if mode == "markdown" else tex
        editing = raw.replace("原有", "用户草稿\r\n原有")
        target.write_bytes(b"\xef\xbb\xbf" + raw.encode())
        reference = outside/"safe.tex"
        reference.write_text("外部文件")
        (root/"linked").symlink_to(outside, target_is_directory=True)
        (root/"dangling.tex").symlink_to(outside/"missing.tex")
        directory = sandbox/"TeXeed-project-tools-0123456789abcdef0123456789abcdef"
        directory.mkdir(mode=0o700)
        env = dict(os.environ, TEXEED_HOME=str(home))
        plan = Plan(mode)
        with server_for(plan) as port:
            def call(command, expected=True, **fields):
                result = subprocess.run(bridge, env=env, input=encode(dict(command=command, root=str(root), **fields)),
                                        capture_output=True, timeout=10)
                assert result.returncode == 0, result.stderr
                response = json.loads(result.stdout)
                assert response["ok"] == expected, (command,response)
                return response["result"] if expected else response["error"]
            profile = dict(id="fixture", name="Local", baseUrl=f"http://127.0.0.1:{port}/v1", model="mock", reasoningEffort="", kind="responses")
            call("aiConfigure", aiProfile=profile, activateProfile=True)
            identity = call("aiNotebook")["activeConversationId"]
            call("aiPermission", conversationId=identity, permission=permission)
            assert "链接" in call("aiProjectCreate", expected=False, path="dangling.tex", text="禁止覆盖")
            request = dict(command="aiSend", stream=True, root=str(root), conversationId=identity, profileId="fixture",
                           projectToolMailbox=str(directory), text=prompt)
            if mode == "markdown":
                request.update(text="修改当前文稿两次并保存", activeSource=target.name)
            seen = []
            undo = None
            working = editing
            with subprocess.Popen(bridge, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                  bufsize=0) as process:
                process.stdin.write(encode(request))
                process.stdin.close()
                for line in process.stdout:
                    event = json.loads(line)
                    if event["event"] == "result":
                        assert event["ok"] and event["result"]["conversations"][0]["turns"][-1]["answer"] == "项目工具核验完成。", event
                        continue
                    if event["event"] != "projectTool":
                        continue
                    request = json.loads(event["text"])
                    name = request["name"]
                    seen.append(name)
                    reply = dict(ok=True)
                    if name == "list":
                        reply["text"] = target.name
                    elif name == "read":
                        assert request["path"] == str(target), request
                        reply["text"] = working
                    elif name == "replace":
                        assert request["expected"] == working and request["offset"] == working.index("原有" if undo is None else "模型修改")
                        undo = working
                        working = working[:request["offset"]] + request["replacement"] + working[request["offset"]+request["length"]:]
                        assert target.read_bytes() == b"\xef\xbb\xbf" + raw.encode()
                    elif name == "create":
                        call("aiProjectCreate", path=request["relative"], text=request["content"])
                    elif name == "save":
                        call("save", mainPath=str(target), changes={str(target):dict(original=raw, content=working)})
                        reply["text"] = "已保存项目修改。"
                    elif name == "compile":
                        assert request.get("relative") is None and target.read_bytes() == b"\xef\xbb\xbf" + working.encode()
                        reply["text"] = "编译成功，入口：main.tex。"
                    else:
                        raise AssertionError(request)
                    staged = directory/(event["id"]+".pending")
                    staged.write_bytes(encode(reply))
                    staged.rename(directory/(event["id"]+".json"))
                assert process.wait(timeout=10) == 0
            assert reference.read_text() == "外部文件" and not (outside/"evil.tex").exists() and not (sandbox/"outside.tex").exists()
            if mode == "readonly":
                assert seen == ["list"] and target.read_bytes() == b"\xef\xbb\xbf" + raw.encode(), seen
                return
            if mode == "markdown":
                assert seen == ["list", "read", "read", "read", "read", "replace", "read", "replace", "save"], seen
                assert working == editing.replace("原有", "再次写入")
                assert target.read_bytes() == b"\xef\xbb\xbf" + working.encode()
                backups = list((home/"ai"/"backups").glob("*/*-draft.md"))
                assert len(backups) == 1 and backups[0].read_bytes().decode() == editing
                return
            assert seen == ["list","read","read","read","replace","create","save","compile"], seen
            assert undo == editing and "模型修改\r\n" in working
            assert target.read_bytes() == b"\xef\xbb\xbf" + working.encode()
            assert (root/"chapters"/"new.tex").read_text() == created
            backups = list((home/"ai"/"backups").glob("*/*-main.tex"))
            assert len(backups) == 1 and backups[0].read_bytes().decode() == editing

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", nargs="?", type=Path, default=bundled_bridge)
    bridge = bridge_command(parser.parse_args().bridge)
    for mode, permission in (("full", "fullAccess"), ("ask", "askBeforeShell"), ("readonly", "readOnly"), ("markdown", "fullAccess")):
        run(bridge, mode, permission)
        print("PASS", mode, "tools are scoped, permission checked, host CAS/backup/atomic create/save preserve disk state")
