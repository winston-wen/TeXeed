#!/usr/bin/env python3
"""Exercise hidden native AI draft undo with isolated notebooks and a loopback model."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile
from threading import Thread

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
BASELINE = "68ab991"


def build(binary, baseline, revision=BASELINE):
    sources = binary.parent / "sources"
    if baseline:
        snapshot = binary.parent / "snapshot"
        snapshot.mkdir()
        archive = subprocess.check_output(mac_history.archive(revision, SOURCE.as_posix()), cwd=ROOT)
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


def trial(binary, folder, bridge, *, baseline=False, formal=False, attribution=False, navigation=False, words=False):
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

    if words:
        suite = "paragraphs" if words == "paragraphs" else "words"
        word_cases = ROOT / f"tests/performance-baselines/macos-ai-composer-{suite}-20261214/words.json"
        env["TEXEED_WORD_CASES"] = str(word_cases)
    if navigation:
        flags.append("--navigation")

    def appkit():
        with (folder / "events.json").open("w") as output, (folder / "native.log").open("w") as log:
            subprocess.run([binary, project, index, *flags], env=env, stdout=output,
                           stderr=log, check=True, timeout=65 if navigation or words else 35)

    if baseline or formal or navigation or words:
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
    result = json.loads((folder / "events.json").read_text())
    if words and not baseline:
        for case in json.loads(word_cases.read_text()):
            actual = result[case["name"]]
            if "offsets" in case:
                for i, (expected, y) in enumerate(zip(case["offsets"], actual["offsets"], strict=True)):
                    assert abs(y - expected) <= 0.251, (case["name"], i, expected, y)
            for step, (a, b, text) in zip(case["expected"], actual["steps"], strict=True):
                assert step[0] is None or step[:2] == [a, b], (case["name"], step, a, b, text)
                assert text == (step[2] if len(step) == 3 else case["text"]), (case["name"], step, text)
            assert actual["saved"] == actual["steps"][-1][-1], case["name"]
    if navigation and not baseline:
        verify_navigation(result["navigation"])
        verify_columns(result["mixed"])
        for (size, w), row in zip(((n, w) for n in (160, 320) for w in range(560, 569)), result["wrap"], strict=True):
            width = w - (120 if size == 160 else 134)
            count = int(width / 7.5)
            assert row == [size, w, count, 56, 56 + 7.5 * count, width], row
    return result


def verify_navigation(rows):
    # KUMA uses CRLF. The native fixture uses one LF between the same twelve lines.
    first, last = 29 / 30, 180 - 17 / 60
    expected = [
        ("undo", 4, 0, 0), ("redo", 5, 0, 0), ("select", 0, 5, 0),
        ("home", 99, 0, 180), ("extendEnd", 99, 8, 180), ("start", 0, 0, first),
        ("extendAll", 0, 107, 180), ("left", 0, 0, 0), ("end", 107, 0, last),
        ("all", 0, 107, last), ("right", 107, 0, 180),
    ]
    for prefix, extra in [("", 0), ("tall-", 10)]:
        edge = last - extra
        page = 60 + (first if extra else 0)
        expected.extend((prefix + label, start, length, top) for label, start, length, top in [
            ("docStart", 0, 0, first), ("docEnd", 107, 0, edge), ("docStartAgain", 0, 0, first),
            ("pageUp", 0, 0, 0), ("pageDown", 27, 0, page), ("extendPageDown", 27, 27, page + 60),
            ("extendStart", 0, 27, first), ("last", 107, 0, edge), ("pageBack", 80, 0, edge - 60),
            ("extendPageBack", 53, 27, edge - 120), ("reverseEnd", 80, 27, 180 - extra),
            ("finishPage", 107, 0, 180 - extra),
        ])
    expected.extend([("wrapHome", 116, 0, 0), ("wrapEnd", 116, 44, 0)])
    for row, (key, start, length, top) in zip(rows, expected, strict=True):
        assert row["key"] == key and row["focus"], row
        assert row["range"] == [start, length], row
        y, _, height = row["clip"]
        tolerance = 0.5 / row["scale"] + 0.001
        assert abs(y - top) <= tolerance and height == (70 if key.startswith("tall-") else 60), row
        if "drafts" in row:
            assert row["drafts"] == ["左栏原稿" if key == "undo" else "左栏原稿甲", "右栏原稿乙"], row
            continue
        wrapped = key.startswith("wrap")
        assert row["textWidth"] == (440 if wrapped else 426), row
        lines = row["lines"]
        assert [line[1] for line in lines] == ([58, 58, 44] if wrapped else [9] * 11 + [8]), row
        for i, (_, _, pos, _) in enumerate(lines):
            baseline = pos + row["baseline"] - y
            expected_y = i * 20 + 15.44 - top
            assert abs(baseline - expected_y) <= tolerance, row


def verify_columns(rows):
    reference = ROOT / "tests/performance-baselines/macos-ai-composer-anchor-20261214/columns.json"
    steps = [(name, step) for name, case in json.loads(reference.read_text()).items() for step in case["steps"]]
    for row, (name, (_, anchor, active, *offset)) in zip(rows, steps, strict=True):
        assert row["key"].startswith(name + "-") and row["focus"], row
        assert row["range"] == [min(anchor, active), abs(active - anchor)], row
        assert row["textWidth"] == 426 and row["clip"][2] == 60, row
        if offset:
            assert abs(row["clip"][0] - offset[0]) <= 0.5 / row["scale"] + 0.001, row
        if name == "soft":
            assert [line[0] for line in row["lines"]] == list(range(0, 640, 56)), row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-composer-undo")
    parser.add_argument("--reuse-binaries", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--attribution", action="store_true", help="Compare equivalent edits on both builds, calling native actions on the older navigation baseline")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--navigation", action="store_true")
    mode.add_argument("--words", action="store_true")
    mode.add_argument("--paragraphs", dest="words", action="store_const", const="paragraphs")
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
            build(binary, revision == "baseline", "7e95f479" if args.words == "paragraphs" else "6030d7ea" if args.words else "b59311dc" if args.navigation else BASELINE)
    if args.build_only:
        return
    if not args.pairs:
        for revision in ("baseline", "candidate"):
            trial(binaries / revision / "probe", evidence / revision, args.bridge, baseline=revision == "baseline", navigation=args.navigation, words=args.words)
        return

    def sample(revision, label):
        return trial(binaries / revision / "probe", evidence / label, args.bridge,
                     baseline=revision == "baseline", formal=True, attribution=args.attribution, navigation=args.navigation, words=args.words)

    for revision in ("baseline", "candidate"):
        sample(revision, f"warmup-{revision}")
    pairs = []
    for i in range(args.pairs):
        order = ("baseline", "candidate") if i % 2 == 0 else ("candidate", "baseline")
        pairs.append({revision: sample(revision, f"{i + 1}-{revision}") for revision in order})
    (evidence / "pairs.json").write_text(json.dumps(pairs, indent=2) + "\n")


if __name__ == "__main__":
    main()
