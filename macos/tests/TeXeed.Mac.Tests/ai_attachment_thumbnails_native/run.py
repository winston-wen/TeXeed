#!/usr/bin/env python3
"""Verify the AppKit attachment popup and synthetic mixed clipboard using a local model fixture."""
import argparse
import base64
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
from threading import Thread
import zlib

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


class Model(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.reply(json.dumps({"data": [{"id": "fixture"}]}).encode(), "application/json")

    def do_POST(self):
        self.server.requests.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        done = {"type": "response.completed", "response": {"output": [
            {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "Uploaded and live files received."}]}
        ]}}
        self.reply(("data: " + json.dumps(done) + "\n\n").encode(), "text/event-stream")

    def reply(self, body, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def png(pixels):
    def chunk(kind, payload):
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))

    header = struct.pack(">IIBBBBB", 2, 2, 8, 6, 0, 0, 0)
    rows = b"\0" + bytes(pixels[:8]) + b"\0" + bytes(pixels[8:])
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def seed(project, core):
    for name in ("docs", "images", "empty"):
        (project / name).mkdir(parents=True)
    (project / "docs/one.txt").write_text("WRITTEN-OLD")
    (project / "earlier.txt").write_text("WRITTEN-OLD")
    image = png([180, 100, 40, 255, 40, 100, 180, 255, 100, 180, 40, 255, 100, 40, 180, 255])
    (project / "images/tiny.png").write_bytes(image)
    (project / "changed.png").write_bytes(png([0, 255, 0, 255] * 4))
    (project / ("prefix-" + "长" * 55) / "目标😀e\u0301文件夹").mkdir(parents=True)
    (project / ("中" * 65 + "末尾END😀e\u0301")).mkdir()
    files = [{"Name": "legacy.png", "MimeType": "image/png", "Base64": base64.b64encode(image).decode()},
             {"Name": "broken.png", "MimeType": "image/png", "Base64": "invalid base64"}]
    legacy = {"Id": "legacy-group", "Number": 1, "Title": "Legacy image group", "EntryKind": "attachment", "Files": files}
    conversation = {"Id": "fixture", "Title": "Synthetic attachments", "Permission": 2,
                    "Draft": "KEEP-COMPOSER", "Entries": [legacy]}
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    notebook.write_text(json.dumps({"ActiveConversationId": "fixture", "Conversations": [conversation]}))


def compile_probe(sources, workspace, baseline=False):
    snapshot = workspace / "sources"
    shutil.copytree(sources, snapshot)
    delegate = snapshot / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    for filename, original, replacement in [
            ("AIWorkspaceView.swift", "let inputs = Self.inputs(from: NSPasteboard.general)",
             "let inputs = Self.inputs(from: AttachmentProbe.clipboard)"),
            ("AIConversationDialogs.swift", "if let data = aiPNG(from: .general)",
             "if let data = aiPNG(from: AttachmentProbe.clipboard)")]:
        file = snapshot / filename
        code = file.read_text()
        if filename == "AIWorkspaceView.swift" and not code.count(original):
            original = "if !acceptPastedAttachments(NSPasteboard.general)"
            replacement = "if !acceptPastedAttachments(AttachmentProbe.clipboard)"
        if code.count(original) != 1:
            raise ValueError("Update the named-pasteboard fixture for " + filename)
        file.write_text(code.replace(original, replacement, 1))
    binary = workspace / "probe"
    flags = ["-D", "ATTACHMENT_GROUPS_BASELINE"] if baseline else []
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *flags, *sorted(snapshot.glob("*.swift")),
                    HERE / "Probe.swift", "-o", binary], check=True)
    return binary


def run_probe(binary, bridge, workspace, measure=False):
    project, core, home = (workspace / name for name in ("project", "core", "home"))
    home.mkdir(parents=True)
    seed(project, core)
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home))
    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as server:
        server.requests = []
        listener = Thread(target=server.serve_forever, daemon=True)
        listener.start()
        try:
            profile = {"id": "local-attachments", "name": "Synthetic attachments", "kind": "responses",
                       "baseUrl": f"http://127.0.0.1:{server.server_port}/v1", "model": "fixture"}
            command = {"command": "aiConfigure", "aiProfile": profile, "activateProfile": True}
            result = subprocess.run([bridge], env=env, input=json.dumps(command), capture_output=True, text=True, timeout=15, check=True)
            assert json.loads(result.stdout)["ok"], result.stdout
            result = subprocess.run([binary, project] + (["--measure"] if measure else []), env=env, timeout=50,
                                    capture_output=True, text=True)
            print(result.stdout + result.stderr, end="", flush=True)
            (workspace / "replay.log").write_text(result.stdout + result.stderr)
            (workspace / "requests.json").write_text(json.dumps(server.requests, ensure_ascii=False, indent=2))
            result.check_returncode()
            if measure:
                return json.loads(next(line for line in result.stdout.splitlines() if line.startswith("{")))
            payload = json.dumps(server.requests, ensure_ascii=False)
            assert len(server.requests) == 1 and "WRITTEN-OLD" in payload and "WRITTEN-NEW" in payload, payload
            print("PASS loopback request delivered immutable upload and changed live file")
        finally:
            server.shutdown()
            listener.join()


def verify_legacy_row_removal(bridge, workspace):
    project, core = workspace / "project", workspace / "core"
    project.mkdir(parents=True)
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    sample = {"Name": "old.txt", "MimeType": "text/plain", "Base64": "b2xk"}
    pure = {"Id": "legacy-pure", "Title": "附件：old.txt", "Files": [sample]}
    mixed = {"Id": "legacy-mixed", "Title": "附件和批注", "Question": "KEEP-NOTE", "Files": [sample]}
    conversation = {"Id": "fixture", "Title": "Legacy removal", "Entries": [pure, mixed]}
    notebook.write_text(json.dumps({"ActiveConversationId": "fixture", "Conversations": [conversation]}, ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(core))

    def request(command, **fields):
        payload = {"command": command, "root": str(project), "conversationId": "fixture", **fields}
        process = subprocess.run([bridge], input=json.dumps(payload), env=env, capture_output=True, text=True, timeout=12, check=True)
        reply = json.loads(process.stdout)
        assert reply["ok"], reply
        return reply["result"]

    attachments = request("aiNotebook")["conversations"][0]["attachments"]
    for entry in attachments:
        fields = {"attachmentId": entry["id"], "attachmentItemId": entry["rows"][0]["id"]}
        request("aiAttachmentRemove", **fields)
        request("aiAttachmentRemove", **fields)
    stored = json.loads(notebook.read_text())["Conversations"][0]["Entries"]
    assert [entry["Id"] for entry in stored] == ["legacy-mixed"], stored
    assert stored[0]["Question"] == "KEEP-NOTE" and not stored[0]["Files"]
    print("PASS legacy last row removal is idempotent and preserves the mixed annotation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--baseline-sources", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/mixed-attachments", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    workspace = Path(tempfile.mkdtemp(prefix="attachment-preview-", dir=args.output.resolve()))
    print("Evidence:", workspace, flush=True)
    candidate = compile_probe(args.sources, workspace / "candidate")
    bridge = args.bridge.resolve()
    run_probe(candidate, bridge, workspace / "verify")
    verify_legacy_row_removal(bridge, workspace / "legacy")
    if args.baseline_sources:
        baseline = compile_probe(args.baseline_sources, workspace / "baseline", baseline=True)
        baseline_bridge = args.baseline_bridge.resolve() if args.baseline_bridge else bridge
        variants = [("baseline", baseline, baseline_bridge), ("candidate", candidate, bridge)]
        pairs = []
        for index in range(6):
            pair = {name: run_probe(binary, runtime, workspace / f"sample-{index}-{name}", measure=True)
                    for name, binary, runtime in variants[::(-1 if index % 2 else 1)]}
            if index:
                pairs.append(pair)
        (workspace / "measurements.json").write_text(json.dumps(pairs, indent=2) + "\n")


if __name__ == "__main__":
    main()
