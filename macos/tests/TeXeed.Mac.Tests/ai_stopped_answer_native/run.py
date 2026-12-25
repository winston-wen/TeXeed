#!/usr/bin/env python3
"""Compare the native stopped-answer menu and exercise an actual local, interrupted response."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import runpy
import subprocess
import tempfile
from threading import Event, Thread

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
BUILD = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
BUILD.__globals__["HERE"] = HERE
STAMP = "2026-12-06T01:00:00Z"
PARTIAL = "先给中止内容，选这几个字。"


def seed(folder, formal):
    project = folder / "Project"
    project.mkdir(parents=True)
    (project / "fixture.tex").write_text("\\documentclass{article}\n\\begin{document}fixture\\end{document}\n")
    home = folder / "core"
    index = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    index.parent.mkdir(parents=True)

    def turn(key, question, answer, *, incomplete=True, **state):
        return dict(Id=key, Question=question, Prompt=question, Answer=answer, Incomplete=incomplete,
                    SentAt=STAMP, CreatedAt=STAMP,
                    Segments=[dict(Id=key + "-segment", Kind="final", Text=answer, CreatedAt=STAMP)], **state)

    turns = [
        turn("original", "原始历史", "这轮旧回答必须保留。", incomplete=False, AnsweredAt=STAMP),
        turn("program-stop", "旧的程序中止", "这段程序中止旧稿依然存在。", EndedAt=STAMP, EndReason="program"),
        turn("dangling", "未写结束时间", "尚无结束时间的草稿片段。", EndReason="program"),
        turn("active-form", "练习仍在继续", "仍在继续的练习原文。", EndReason="program", InputAttemptId="pending"),
    ]
    if formal:
        turns.append(turn("seed-user-stop", "给出可供选择的段落。", PARTIAL, EndedAt=STAMP, EndReason="user"))
    fixture = dict(ActiveConversationId="stopped-fixture", Conversations=[
        dict(Id="stopped-fixture", Title="中止回答测试", Draft="保留这份主草稿" if formal else "", Permission=2, Turns=turns)
    ])
    index.write_text(json.dumps(fixture, ensure_ascii=False))
    (folder / "fixture.json").write_text(json.dumps(fixture, ensure_ascii=False, indent=2))
    return project, home, index


def trial(folder, executable, bridge, *, baseline, formal=False):
    project, home, index = seed(folder, formal)
    flags = (["--baseline"] if baseline else []) + (["--formal"] if formal else [])
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    release = Event()
    requests = []

    def run():
        with (folder / "events.json").open("w") as output, (folder / "native.log").open("w") as log:
            subprocess.run([executable, project, *flags], env=env, stdout=output, stderr=log,
                           check=True, timeout=45)

    if formal:
        run()
    else:
        class Provider(BaseHTTPRequestHandler):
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
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                requests.append(data)
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                event = dict(type="response.output_text.delta", item_id="live-answer", output_index=0, delta=PARTIAL)
                self.wfile.write(("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode())
                self.wfile.flush()
                release.wait(45)

        with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
            worker = Thread(target=server.serve_forever, daemon=True)
            worker.start()
            url = f"http://127.0.0.1:{server.server_port}/v1"
            profile = dict(Id="stopped", Name="Interrupted loopback", BaseUrl=url, Kind="responses",
                           Model="fixture", ReasoningEffort="")
            (home / "ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="stopped", Profiles=[profile])))
            try:
                run()
            finally:
                release.set()
                server.shutdown()
                worker.join()
        assert len(requests) == 1 and "给出可供选择的段落。" in json.dumps(requests[0], ensure_ascii=False)
        data = json.loads(index.read_text())
        by_id = {row["Id"]: row for row in data["Conversations"]}
        parent = by_id["stopped-fixture"]
        actual = parent["Turns"][-1]
        assert actual["Incomplete"] is True and actual["EndReason"] == "user" and actual["EndedAt"]
        assert parent["Draft"] == "保留这份主草稿" and actual["Answer"] == PARTIAL
        if not baseline:
            assert len(parent["Entries"]) == 1 and parent["Entries"][0]["AnswerAnchor"]["Quote"] == "中止内容"
            assert len(parent["Bookmarks"]) == 1 and parent["Bookmarks"][0]["Anchor"]["Quote"] == "中止内容"
            child, = [value for value in by_id.values() if value.get("ParentConversationId") == "stopped-fixture"]
            assert child["BranchAnchor"]["TurnId"] == actual["Id"] and child.get("Turns", []) == []
            inherited = child["InheritedTurns"][-1]
            assert inherited["Id"] == actual["Id"] and inherited["Answer"] == actual["Answer"]
    return json.loads((folder / "events.json").read_text())


def build(directory, source_root):
    return BUILD(source_root, directory, "Probe.swift", ("-Onone", "-j", "6"), foreground=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--before", default="973acd7")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/native-stopped-answer", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    if args.pairs and not args.baseline_bridge:
        parser.error("provide the matching --baseline-bridge for paired runs")
    args.output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(prefix="run-", dir=args.output.resolve()))
    print(evidence, flush=True)
    candidate = args.probe or build(evidence / "candidate-build", ROOT)
    before = args.baseline_probe
    if args.baseline_bridge and not before:
        snapshot = evidence / "baseline-snapshot"
        snapshot.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.before, SOURCE), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", snapshot], input=archive, check=True)
        before = build(evidence / "baseline-build", snapshot)

    def sample(label, baseline=False, formal=False):
        return trial(evidence / label, before if baseline else candidate,
                     (args.baseline_bridge if baseline else args.bridge).resolve(), baseline=baseline, formal=formal)

    if not args.pairs:
        sample("candidate")
        if before:
            sample("baseline", baseline=True)
        return

    sample("warmup-before", baseline=True, formal=True)
    sample("warmup-after", formal=True)
    pairs = []
    for index in range(args.pairs):
        order = [True, False] if index % 2 == 0 else [False, True]
        pairs.append({("baseline" if baseline else "candidate"): sample(f"pair-{index}-{baseline}", baseline, True)
                      for baseline in order})
    (evidence / "pairs.json").write_text(json.dumps(pairs, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
