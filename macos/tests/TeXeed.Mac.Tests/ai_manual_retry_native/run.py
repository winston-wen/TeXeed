"""Check user-stop and HTTP 400 retries through AppKit with only a loopback provider."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import platform
import statistics
import subprocess
import tempfile
from threading import Lock, Thread
import time

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = "src/TeXeed.Mac/Sources/TeXeedMac"
MARKER = "read-only fixture with distinct SPRING-STONE content"
PARTIAL = "旧轮只保存这一段青石残片"


def build(root, directory, optimize):
    helper = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    helper.__globals__["HERE"] = HERE
    exe = helper(root, directory, "Probe.swift", ("-O", "-j", "5") if optimize else ("-j", "8"), foreground=False)
    fonts = exe.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    return exe


def setup(folder):
    project = folder / "project"
    project.mkdir(parents=True)
    (project / "main.tex").write_text(MARKER + "\n")
    home = folder / "home"
    storage = home / "ai/projects"
    storage.mkdir(parents=True)
    alternate = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
    if alternate.is_dir():
        target = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
        target.mkdir(parents=True)
        for name in ("segoeui.ttf", "msyh.ttc"):
            if (alternate / name).is_file():
                shutil.copy2(alternate / name, target)
    timestamp = "2026-12-07T01:00:00+08:00"
    turns = []
    for n in range(12):
        text = "\n\n".join(f"可见的历史正文 {n}。需要保留的第 {m} 段。" for m in range(5))
        turns.append(dict(Id=f"old-{n}", Question=f"历史提问 {n}", Answer=text,
                          CreatedAt=timestamp, SentAt=timestamp, AnsweredAt=timestamp,
                          Segments=[dict(Id=f"s-{n}", Kind="final", Text=text, CreatedAt=timestamp)]))
    original = dict(ActiveConversationId="manual", Conversations=[
        dict(Id="manual", Title="手动重试夹具", Draft="", Turns=turns, FutureField={"retain": True},
             SelectedModelId="fixture", SelectedReasoningEffort=""),
        dict(Id="independent", Title="另一会话", Draft="不提交的第二会话草稿", Turns=[])])
    database = storage / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    database.write_text(json.dumps(original, ensure_ascii=False))
    return home, project, database


def event(body):
    return ("data: " + json.dumps(body, ensure_ascii=False) + "\n\n").encode()


def done(*items):
    return event(dict(type="response.completed", response=dict(output=items)))


def message(text):
    return dict(type="message", role="assistant", content=[dict(type="output_text", text=text)])


def read_file():
    return dict(type="function_call", id="same-read-id", call_id="same-read-id",
                name="read_source", arguments=json.dumps(dict(file="main.tex", start_line=1, line_count=1)))


def encode(obj):
    return json.dumps(obj, ensure_ascii=False)


def run(exe, bridge, folder, baseline=False):
    home, project, database = setup(folder)
    print("Evidence:", folder, flush=True)
    sent = []
    lock = Lock()

    class Endpoint(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"data":[{"id":"fixture"}]}')

        def release(self, index):
            for _ in range(800):
                if (folder / f"release-{index}").exists():
                    return True
                time.sleep(.02)
            return False

        def stream(self, body, hold=None):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            if hold is None:
                self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.wfile.flush()
            if hold is not None:
                self.release(hold)

        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            with lock:
                index = len(sent)
                sent.append(request)
            (folder / f"request-{index}.json").write_text(encode(request))
            try:
                if index == 0:
                    self.stream(done(read_file()))
                elif index == 1:
                    self.send_error(503, "isolated overload after the read")
                elif index == 2:
                    self.stream(event(dict(type="response.output_text.delta", delta=PARTIAL)), 2)
                elif index == 3 and self.release(3):
                    self.stream(done(read_file()))
                elif index == 4:
                    self.stream(done(message("新轮 A 独立答复。")))
                elif index == 5:
                    self.send_error(400, "isolated fixture HTTP 400")
                elif index == 6 and self.release(6):
                    self.stream(done(message("新轮 B 独立答复。")))
                else:
                    self.send_error(400, f"unexpected fixture message {index}")
            except (BrokenPipeError, ConnectionResetError):
                pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Endpoint)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    (home / "ai/mac-profiles.json").write_text(encode(dict(ActiveProfileId="fixture", Profiles=[dict(
        Id="fixture", Name="Isolated retry", BaseUrl=f"http://127.0.0.1:{server.server_port}/v1",
        Model="fixture", ReasoningEffort="", Kind="responses")])))
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    try:
        subprocess.run([exe, project, folder, database, *(["--record-baseline"] if baseline else [])],
                       env=env, check=True, timeout=59)
        assert len(sent) == 7, len(sent)
        saved = json.loads(database.read_text())["Conversations"]
        before_a = json.loads((folder / "before-0.json").read_text())["Conversations"]
        before_b = json.loads((folder / "before-1.json").read_text())["Conversations"]
        assert saved[0]["Turns"][:12] == before_a[0]["Turns"][:12]
        assert saved[1] == before_a[1] == before_b[1]
        assert saved[0]["FutureField"] == {"retain": True}
        assert saved[0]["Draft"] == "独立未发送草稿 1"
        assert (project / "main.tex").read_text() == MARKER + "\n"
        assert MARKER in encode(sent[1]["input"][-1]) and MARKER in encode(sent[4]["input"][-1])
        assert sent[1]["input"] == sent[2]["input"], "HTTP 503 replayed a host read or changed the in-flight request"
        assert all("本次为上一轮中止后的重试" in sent[i]["instructions"] for i in (3, 6))
        assert "本次为上一轮中止后的重试" not in sent[2]["instructions"]
        assert "独立未发送草稿" not in encode(sent[3]["input"]) + encode(sent[6]["input"])
        second = saved[0]["Turns"][12:]
        if baseline:
            assert len(second) == 2 and second[0]["Id"] == before_a[0]["Turns"][-1]["Id"]
        else:
            assert len(second) == 4 and len({turn["Id"] for turn in second}) == 4
            assert second[0] == before_a[0]["Turns"][-1] and second[2] == before_b[0]["Turns"][-1]
            assert [t["Prompt"] for t in second] == [second[0]["Prompt"]]*2 + [second[2]["Prompt"]]*2
            assert [t["EndReason"] for t in second] == ["user", None, "program", None]
            assert "新轮 A 独立答复。" in second[1]["Answer"] and PARTIAL not in second[1]["Answer"]
            assert "新轮 B 独立答复。" in second[3]["Answer"]
            assert PARTIAL in encode(sent[3]["input"][:-1]) and "历史操作观察" in encode(sent[3]["input"][:-1])
            assert MARKER in encode(sent[3]["input"][:-1])
            assert "AI 请求未完成 · HTTP 400" in encode(sent[6]["input"][:-1])
            assert second[0]["Prompt"] in encode(sent[3]["input"][-1]) and second[2]["Prompt"] in encode(sent[6]["input"][-1])
            assert not any(item.get("type", "").startswith("function_call") for item in sent[3]["input"])
        return json.loads((folder / "metrics.json").read_text())
    finally:
        for index in (2, 3, 6):
            (folder / f"release-{index}").touch()
        server.shutdown()
        worker.join()
        server.server_close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--exe", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    if args.baseline and not args.baseline_bridge:
        parser.error("--baseline requires --baseline-bridge")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="retry-", dir=args.output.resolve()))
    if not args.baseline:
        run(args.exe or build(ROOT, folder / "build", False), args.bridge, folder / "sample")
        return
    old = folder / "source"
    old.mkdir()
    snapshot = subprocess.check_output(mac_history.archive(args.baseline, SWIFT), cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", old], input=snapshot, check=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        candidate = pool.submit(build, ROOT, folder / "candidate", True) if not args.exe else None
        previous = pool.submit(build, old, folder / "previous", True)
        versions = [("previous", previous.result(), args.baseline_bridge), ("candidate", args.exe or candidate.result(), args.bridge)]
    pairs = []
    for round_id in range(args.pairs + 2):
        results = {}
        for name, exe, bridge in versions[::(-1 if round_id % 2 else 1)]:
            results[name] = run(exe, bridge, folder / f"p{round_id}-{name}", name == "previous")
        pairs.append(dict(warmup=round_id < 2, **results))
    medians = [
        {key: {label: statistics.median(p[label][n][key] for p in pairs if not p["warmup"])
               for label, _, _ in versions}
         for key in ("invokeMs", "requestMs", "heapDelta", "controlsDelta")}
        for n in range(2)]
    summary = dict(baseline=args.baseline, hardware=platform.machine(),
                   macOS=subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
                   swift=subprocess.check_output(["xcrun", "swiftc", "--version"], text=True).splitlines()[0],
                   bridgeSHA256={label: sha256(bridge.read_bytes()).hexdigest() for label, _, bridge in versions},
                   medians=medians, pairs=pairs)
    (folder / "paired.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print(encode(medians))


if __name__ == "__main__":
    main()
