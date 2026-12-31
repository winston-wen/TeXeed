"""Exercise connection recovery without a real provider, account or user notebook."""
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Event, Thread
import time
from loopback_server import LoopbackServer

bridge = Path(sys.argv[1]).resolve()
private = "provider-private-url-or-prompt"
catalog, seen, bodies = [], [], []
hold = Event()


class Service(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self, status, body, mime="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        status = catalog.pop(0)
        seen.append(status)
        self.respond(status, b'{"data":[{"id":"fixture"}]}' if status == 200 else private.encode())

    def do_POST(self):
        bodies.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        if len(bodies) == 1:
            self.respond(401, json.dumps(dict(error=dict(code="invalid_api_key", message=private))).encode())
            return
        if len(bodies) == 3:
            hold.wait(15)
            return
        output = [dict(type="message", role="assistant", content=[dict(type="output_text", text="recovered")])]
        frame = dict(type="response.completed", response=dict(output=output))
        self.respond(200, ("data: " + json.dumps(frame) + "\n\n").encode(), "text/event-stream")


with tempfile.TemporaryDirectory(prefix="texeed-reconnect-") as temp, LoopbackServer(Service) as server:
    home = Path(temp) / "state"
    env = dict(os.environ, TEXEED_HOME=str(home))
    Thread(target=server.serve_forever, daemon=True).start()

    def call(command, problem=None, **options):
        payload = dict(command=command, root=temp, **options)
        result = subprocess.run([bridge], env=env, text=True, input=json.dumps(payload), capture_output=True, timeout=25)
        assert private not in result.stdout + result.stderr
        reply = json.loads(result.stdout.splitlines()[-1])
        if problem:
            assert not reply["ok"] and problem in str(reply), reply
        else:
            assert reply["ok"], reply
            return reply["result"]

    try:
        for name in ("main", "secondary"):
            profile = dict(id=name, name=name, kind="responses", model="fixture",
                           baseUrl=f"http://127.0.0.1:{server.server_port}/v1")
            call("aiConfigure", aiProfile=profile, activateProfile=name == "main")
        catalog.extend([503, 200])
        assert call("aiModels", profileId="secondary")[0]["id"] == "fixture"
        assert seen == [503, 200] and call("aiProfiles")["activeProfileId"] == "main"
        for codes, advice in [([500, 502], "检查网络"), ([401], "重新登录"), ([403], "权限"),
                              ([404], "模型服务地址"), ([429], "频繁"), ([201], "格式")]:
            seen.clear()
            catalog.extend(codes)
            call("aiModels", advice, profileId="main")
            assert seen == codes and not catalog
        cid = call("aiNotebook")["activeConversationId"]
        params = dict(conversationId=cid, profileId="main")
        failed = call("aiSend", text="test", **params)["conversations"][0]["turns"][-1]
        assert failed["canRetry"] and "已失效" in failed["error"], failed
        call("aiDraft", conversationId=cid, text="保留未发送的下一条")
        retried = call("aiSend", turnId=failed["id"], **params)["conversations"][0]
        assert retried["draft"] == "保留未发送的下一条" and retried["turns"][-1]["answer"] == "recovered"
        assert private not in json.dumps(bodies)
        assert all(private.encode() not in file.read_bytes() for file in home.rglob("*.json"))
        print("PASS catalog retry, profile isolation, local advice, failed send, durable retry and draft")
        # The transient host exits only after the question has reached disk.
        # Keep stdout open to distinguish parent loss from a broken pipe.
        host = """
import json, os, subprocess, sys
os.environ['TEXEED_STREAM_HOST'] = str(os.getpid())
with open(sys.argv[2], 'wb') as log:
    child = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=log)
    child.stdin.write(sys.stdin.buffer.read())
    child.stdin.close()
    print(child.pid, flush=True)
    while True:
        with open(sys.argv[2]) as progress:
            if any(json.loads(line).get('event') == 'accepted' for line in progress if line.endswith(chr(10))):
                os._exit(0)
        import time
        time.sleep(.02)
"""
        payload = json.dumps(dict(command="aiSend", stream=True, root=temp, text="lost host", **params))
        result = subprocess.run([sys.executable, "-c", host, bridge, home / "trace"], env=env, text=True,
                                input=payload, stdout=subprocess.PIPE, timeout=10, check=True)
        for _ in range(80):
            try:
                os.kill(int(result.stdout), 0)
            except ProcessLookupError:
                break
            time.sleep(0.1)
        else:
            raise AssertionError("stream process survived its owner")
        recovered = call("aiNotebook")["conversations"][0]
        assert recovered["draft"] == "保留未发送的下一条"
        assert recovered["turns"][-1]["endReason"] == "program" and recovered["turns"][-1]["canRetry"]
        print("PASS interrupted host retires stream and keeps the retryable question and separate draft")
    finally:
        hold.set()
        server.shutdown()
