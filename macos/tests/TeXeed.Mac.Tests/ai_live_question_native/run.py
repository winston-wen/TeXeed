#!/usr/bin/env python3
"""Check a visible question before, during and after its real saved send checkpoint."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import runpy
import subprocess
import tarfile
import tempfile
from threading import Thread
from time import monotonic, sleep

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
REUSE = HERE.parent / "ai_queue_native/run.py"


def exercise(folder, probe, bridge, baseline=False, measuring=False, history=False):
    project = folder / "project"
    project.mkdir(parents=True)
    material = "材料来源。\n"
    (project / "main.tex").write_text(material, encoding="utf-8")
    home = folder / "home"
    records = home / "ai/projects"
    records.mkdir(parents=True)
    notebook = records / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    older_turns = []
    if history:
        stamp = "2026-12-04T08:00:00Z"
        for index in range(8):
            body = "\n\n".join(f"第 {index + 1} 轮的实验记录，第 {line + 1} 段。" for line in range(14))
            if index == 2:
                body += "\n\n早期正文定位标记"
            older_turns.append(dict(Id=f"older-{index}", Question="回顾本组数据。", Answer=body, CreatedAt=stamp,
                                    SentAt=stamp, AnsweredAt=stamp, Segments=[dict(Id="answer", Kind="final",
                                                                                   Text=body, CreatedAt=stamp)]))
    notebook.write_text(json.dumps(dict(ActiveConversationId="plain", Conversations=[
        dict(Id="plain", Title="实时提问", Permission=2),
        dict(Id="cited", Title="带引文的实时提问", Permission=2, Turns=older_turns),
    ]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    entry = dict(command="aiAnnotationAdd", root=str(project), conversationId="cited", text="参照这一句",
                 annotation=dict(kind="source", sources=[dict(file="main.tex", startLine=1, endLine=1, offset=0,
                                 text="材料来源。", revision=sha256(material.encode()).hexdigest().upper())]))
    seed = subprocess.run([bridge], input=json.dumps(entry), env=env, text=True, capture_output=True, check=True, timeout=15)
    assert json.loads(seed.stdout.splitlines()[-1])["ok"], seed.stdout

    requests = []

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            body = b'{"data":[{"id":"fixture"}]}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            index = len(requests)
            requests.append(payload)
            (folder / f"request-{index}").write_text(json.dumps(payload, ensure_ascii=False))
            deadline = monotonic() + 25
            while not (folder / f"release-{index}").exists():
                if monotonic() >= deadline:
                    self.send_error(400, "Timed out waiting for the native menu probe")
                    return
                sleep(0.015)
            message = dict(type="message", role="assistant",
                           content=[dict(type="output_text", text=f"测试答复 {index}")])
            event = dict(type="response.completed", response=dict(output=[message]))
            body = ("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        base = f"http://127.0.0.1:{server.server_port}/v1"
        (home / "ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="fixture", Profiles=[
            dict(Id="fixture", Kind="responses", Name="Isolated question", BaseUrl=base, Model="fixture", ReasoningEffort="")
        ])))
        flags = ["--baseline"] if baseline else []
        if measuring:
            flags.append("--measurement")
        if history:
            flags.append("--history")
        try:
            proc = subprocess.run([probe, project, folder, *flags], env=env, capture_output=True, text=True, timeout=58)
            (folder / "appkit.log").write_text(proc.stdout + proc.stderr)
            if proc.returncode:
                raise RuntimeError(proc.stdout + proc.stderr)
        finally:
            server.shutdown()
            worker.join()
    assert len(requests) == 2
    conversations = json.loads(notebook.read_text())["Conversations"]
    plain = next(item for item in conversations if item["Id"] == "plain")
    cited = next(item for item in conversations if item["Id"] == "cited")
    assert len(plain["Turns"]) == 1 and len(cited["Turns"]) == 1 + len(older_turns) and not cited.get("Bookmarks")
    if not baseline and not measuring:
        saved = plain["Bookmarks"][0]
        assert saved["Label"] == "实时提问标签" and saved["Anchor"]["TurnId"] == plain["Turns"][0]["Id"]
        assert saved["Anchor"]["Quote"] == "选中文字"
        assert plain["Draft"] == "暂存下一条，不发送。"
    else:
        assert not plain.get("Bookmarks"), "Measurement changed the second scenario's saved inputs"
    return json.loads(proc.stdout.splitlines()[-1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--before")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--history", action="store_true", help="Read an older turn while the cited question is saved")
    parser.add_argument("--wait-file", type=Path, help="Optional local gate before measuring")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-live-question-menu")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="live-question-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    build = runpy.run_path(str(REUSE))["build"]
    build.__globals__["HERE"] = HERE
    probe = args.probe or build(ROOT, folder / "candidate", optimize=True)
    probe = probe.resolve()
    bridge = args.bridge.resolve()
    if not args.before:
        result = exercise(folder / "sample", probe, bridge, history=args.history)
        (folder / "functional.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
        print("PASS pending, saved and referenced questions in AppKit", flush=True)
        return
    if not args.baseline_bridge:
        parser.error("--before requires --baseline-bridge")
    baseline = args.baseline_probe
    if baseline is None:
        old = folder / "old"
        old.mkdir()
        archive = folder / "baseline.tar"
        with archive.open("wb") as output:
            subprocess.run(mac_history.archive(args.before, "src/TeXeed.Mac/Sources"), cwd=ROOT, stdout=output, check=True)
        with tarfile.open(archive) as source:
            source.extractall(old, filter="data")
        baseline = build(old, folder / "baseline", optimize=True)
    builds = [("before", baseline.resolve(), args.baseline_bridge.resolve(), True),
              ("candidate", probe, bridge, False)]
    if args.wait_file:
        print("Ready for paired sampling.", flush=True)
        end = monotonic() + 300
        while not args.wait_file.exists():
            if monotonic() >= end:
                raise TimeoutError("Paired sampling gate did not open")
            sleep(0.2)
    pairs = []
    for i in range(args.pairs + 1):
        result = {}
        for label, executable, runtime, historical in builds if i % 2 == 0 else reversed(builds):
            result[label] = exercise(folder / f"{label}-{i}", executable, runtime, historical, measuring=True)
        if i:
            pairs.append(result)
    (folder / "pairs.json").write_text(json.dumps(dict(before=args.before, warmupPairs=1, pairs=pairs),
                                                  indent=2, ensure_ascii=False) + "\n")
    print("PASS paired native question-menu samples", flush=True)


if __name__ == "__main__":
    main()
