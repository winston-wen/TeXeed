#!/usr/bin/env python3
"""Exercise hidden native AI draft undo with isolated notebooks and a loopback model."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from threading import Thread

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
BASELINE = "68ab991"


def build(binary, baseline):
    sources = binary.parent / "sources"
    if baseline:
        snapshot = binary.parent / "snapshot"
        snapshot.mkdir()
        archive = subprocess.check_output(["git", "archive", BASELINE, SOURCE.as_posix()], cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", snapshot], input=archive, check=True)
        shutil.copytree(snapshot / SOURCE, sources)
    else:
        shutil.copytree(ROOT / SOURCE, sources)
    delegate = sources / "AppDelegate.swift"
    code = delegate.read_text()
    start = code.index("@main struct TeXeedMain")
    end = code.index("@MainActor final class AppDelegate")
    delegate.write_text(code[:start] + code[end:] +
                        "\nextension AppDelegate { func configureAIComposerProbeMenu() { configureMenu() } }\n")
    log = binary.parent / "build.log"
    with log.open("w") as output:
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", "-Onone", "-j", "6",
                        *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", binary],
                       stdout=output, stderr=output, check=True, timeout=180)


def trial(binary, folder, bridge, *, baseline=False, formal=False, attribution=False):
    project = folder / "Project"
    home = folder / "Home"
    project.mkdir(parents=True)
    stamp = "2026-12-06T01:00:00Z"
    (project / "fixture.tex").write_text("\\documentclass{article}\n\\begin{document}fixture\\end{document}\n")
    index = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    index.parent.mkdir(parents=True)
    initial = [("a", "左栏会话", "左栏原稿"), ("b", "右栏会话", "右栏原稿"), ("c", "第三会话", "ab")]
    conversations = [
        dict(Id=f"conversation-{suffix}", Title=title, Draft=draft, Permission=2,
             Turns=[dict(Id=f"turn-{suffix}", Question=f"问题 {suffix}", Answer=f"回答 {suffix}", SentAt=stamp)])
        for suffix, title, draft in initial
    ]
    fixture = dict(ActiveConversationId="conversation-a", Conversations=conversations)
    index.write_text(json.dumps(fixture, ensure_ascii=False))
    (folder / "fixture.json").write_text(json.dumps(fixture, ensure_ascii=False, indent=2))
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    flags = (["--baseline"] if baseline else []) + (["--formal"] if formal else []) + (["--attribution"] if attribution else [])

    def appkit():
        with (folder / "events.json").open("w") as output, (folder / "native.log").open("w") as log:
            subprocess.run([binary, project, index, *flags], env=env, stdout=output,
                           stderr=log, check=True, timeout=35)

    if baseline or formal:
        appkit()
    else:
        class Responses(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def respond(self, data, content_type):
                self.send_response(200)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                self.respond(b'{"data":[{"id":"fixture"}]}', "application/json")

            def do_POST(self):
                payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                (home / "loopback-received").write_text(json.dumps(payload, ensure_ascii=False))
                message = dict(type="message", role="assistant", content=[dict(type="output_text", text="已收到。")])
                event = dict(type="response.completed", response=dict(output=[message]))
                self.respond(("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode(), "text/event-stream")

        with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
            worker = Thread(target=server.serve_forever, daemon=True)
            worker.start()
            base = f"http://127.0.0.1:{server.server_port}/v1"
            (home / "ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="fixture", Profiles=[
                dict(Id="fixture", Kind="responses", Name="Isolated draft", BaseUrl=base, Model="fixture", ReasoningEffort="")
            ])))
            try:
                appkit()
            finally:
                server.shutdown()
                worker.join()
        request = json.loads((home / "loopback-received").read_text())
        assert "左栏原稿ab" in json.dumps(request, ensure_ascii=False)
        notebook = json.loads(index.read_text())
        by_id = {row["Id"]: row for row in notebook["Conversations"]}
        assert len(by_id["conversation-a"]["Turns"]) == 2
        assert by_id["conversation-b"]["Draft"] == "右栏原稿xy" and len(by_id["conversation-b"]["Turns"]) == 1
        assert by_id["conversation-c"]["Draft"] == "ab"
    return json.loads((folder / "events.json").read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-composer-undo")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--attribution", action="store_true", help="Undo the same focused right draft on both builds")
    parser.add_argument("--build-only", action="store_true")
    args = parser.parse_args()
    if args.attribution and not args.pairs:
        parser.error("--attribution requires --pairs")
    args.output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(prefix="native-", dir=args.output))
    print(evidence, flush=True)
    binaries = args.reuse_binaries or evidence
    for revision in ("baseline", "candidate"):
        binary = binaries / revision / "probe"
        if not args.reuse_binaries:
            binary.parent.mkdir()
            build(binary, revision == "baseline")
    if args.build_only:
        return
    if not args.pairs:
        for revision in ("baseline", "candidate"):
            trial(binaries / revision / "probe", evidence / revision, args.bridge, baseline=revision == "baseline")
        return

    def sample(revision, label):
        return trial(binaries / revision / "probe", evidence / label, args.bridge,
                     baseline=revision == "baseline", formal=True, attribution=args.attribution)

    for revision in ("baseline", "candidate"):
        sample(revision, f"warmup-{revision}")
    pairs = []
    for i in range(args.pairs):
        order = ("baseline", "candidate") if i % 2 == 0 else ("candidate", "baseline")
        pairs.append({revision: sample(revision, f"{i + 1}-{revision}") for revision in order})
    (evidence / "pairs.json").write_text(json.dumps(pairs, indent=2) + "\n")


if __name__ == "__main__":
    main()
