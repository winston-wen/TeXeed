#!/usr/bin/env python3
"""Verify an explicitly attached external directory with AppKit and a Responses loopback."""

import argparse
import base64
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import platform
import runpy
from statistics import median
import subprocess
import tempfile
from threading import Thread

from run import HERE, ROOT, STAMP, save

FIXTURE = ROOT / "tests/performance-fixtures/ai-attachment-drop/external-directory.json"
MODEL = runpy.run_path(str(HERE.parent / "ai_attachment_thumbnails_native/run.py"))["Model"]


def call(identity, tool, **arguments):
    return dict(type="function_call", id=identity, call_id=identity,
                name="attachments." + tool, arguments=json.dumps(arguments))


def output_items(payload):
    last_question = max(index for index, item in enumerate(payload["input"]) if item.get("role") == "user")
    return {item["call_id"]: json.loads(item["output"]) for item in payload["input"]
            [last_question + 1:]
            if item.get("type") == "function_call_output"}


def handle_for(root, relative):
    return root + "." + base64.urlsafe_b64encode(relative.encode()).decode().rstrip("=")


class DirectoryModel(MODEL):
    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append(payload)
        try:
            items = self.tools(payload)
        except (AssertionError, KeyError, TypeError, ValueError) as error:
            self.server.errors.append(repr(error))
            items = [self.answer("夹具失败")]
        response = dict(type="response.completed", response=dict(output=items))
        self.reply(("data: " + json.dumps(response) + "\n\n").encode(), "text/event-stream")

    @staticmethod
    def answer(text):
        return dict(type="message", role="assistant", content=[dict(type="output_text", text=text)])

    def tools(self, payload):
        fixture = self.server.fixture
        facts = output_items(payload)
        if not facts:
            items = [call("attachments", "list_attachments", offset=0, limit=10)]
        elif "directory" not in facts:
            entry, = facts["attachments"]["items"]
            assert entry["reference_kind"] == "directory" and entry["folder"].endswith(fixture["folder"] + "/"), entry
            items = [call("directory", "list_attachment_directory", handle=entry["handle"], offset=0, limit=10)]
        elif "current" not in facts:
            listing = facts["directory"]
            entries = {entry["name"]: entry for entry in listing["entries"]}
            assert set(entries) == {fixture["file"], "linked-child.txt"}, entries
            assert entries["linked-child.txt"]["handle"] is None and entries["linked-child.txt"]["error"] == "reparse_point"
            root = listing["handle"]
            items = [
                call("current", "read_attachment", handle=entries[fixture["file"]]["handle"], offset=0, max_chars=200),
                call("sibling", "read_attachment", handle=handle_for(root, "../" + fixture["unattachedFile"]), offset=0, max_chars=200),
                call("symlink", "read_attachment", handle=handle_for(root, "linked-child.txt"), offset=0, max_chars=200),
            ]
        else:
            expected = fixture["originalText"] if len(self.server.requests) == 4 else fixture["changedText"]
            assert facts["current"]["content"] == expected and facts["current"]["live_reference"]
            assert facts["sibling"]["error"] == "unknown_handle" and facts["symlink"]["error"] == "reference_unavailable"
            self.server.reads.append(dict(handle=facts["current"]["handle"], content=expected))
            items = [self.answer("目录读取完成。")]
        return items


def seed(folder, fixture):
    project, core, home = (folder / name for name in ("project", "core", "home"))
    directory = folder / fixture["folder"]
    directory.mkdir(parents=True)
    (directory / fixture["file"]).write_bytes(fixture["originalText"].encode())
    sibling = directory.parent / fixture["unattachedFile"]
    sibling.write_bytes(fixture["unattachedText"].encode())
    (directory / "linked-child.txt").symlink_to(sibling)
    (directory.parent / "linked-dir").symlink_to(directory, target_is_directory=True)
    project.mkdir()
    home.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nFixture.\n\\end{document}\n")
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    path = directory.as_posix() + "/"
    legacy = dict(Id="legacy-directory", Number=1, Title="路径引用：" + path, EntryKind="attachment",
                  Files=[dict(Name=path, MimeType="application/vnd.texeed.directory-reference", Base64="",
                              FolderPath=path, ReferenceKind="directory", ReferencePath=path)])
    conversations = [
        dict(Id="fixture", Title="文件夹夹具", Draft=fixture["draft"], UpdatedAt=STAMP, Permission=2, Turns=[], Entries=[]),
        dict(Id="legacy", Title="旧文件夹夹具", Draft="旧草稿", UpdatedAt=STAMP, Permission=2, Turns=[], Entries=[legacy]),
    ]
    save(notebook, dict(ActiveConversationId="fixture", Conversations=conversations))
    return project, core, home


def run_probe(binary, bridge, folder, fixture, measuring=False, server=None):
    project, core, home = seed(folder, fixture)
    environment = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge.resolve()), CFFIXED_USER_HOME=str(home))
    if server:
        profile = dict(id="drop-fixture", name="Directory fixture", kind="responses",
                       baseUrl=f"http://127.0.0.1:{server.server_port}/v1", model="fixture")
        settings = dict(command="aiConfigure", aiProfile=profile, activateProfile=True)
        result = subprocess.run([bridge.resolve()], input=json.dumps(settings), capture_output=True, text=True,
                                check=True, timeout=15, env=environment)
        assert json.loads(result.stdout)["ok"], result.stdout
    flags = ["--measure"] if measuring else []
    result = subprocess.run([binary.resolve(), project, FIXTURE, "--external-directory", *flags],
                            env=environment, capture_output=True, timeout=55, text=True)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--before-bridge", type=Path)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-external-directory")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="directory-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    fixture = json.loads(FIXTURE.read_text())
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    probe = args.probe or build(ROOT, run / "probe", "Probe.swift", ("-O", "-j", "4"), foreground=False)

    with ThreadingHTTPServer(("127.0.0.1", 0), DirectoryModel) as server:
        server.requests = []
        server.reads = []
        server.errors = []
        server.fixture = fixture
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            result = run_probe(probe, args.bridge, run / "functional", fixture, server=server)
            assert len(server.requests) == 12, len(server.requests)
            payload = json.dumps(server.requests, ensure_ascii=False)
            assert fixture["unattachedText"] not in payload
            before, after, legacy = server.reads
            assert before["handle"] == after["handle"] and before["content"] != after["content"]
            assert after["content"] == legacy["content"] == fixture["changedText"]
            result.update(loopbackRequests=len(server.requests), initialText=before["content"],
                          currentText=after["content"], sameHandleAfterEdit=True,
                          siblingHandleRejected=True, symlinkChildBlocked=True)
            save(run / "functional.json", result)
        finally:
            server.shutdown()
            thread.join()
            if server.errors:
                print("Loopback failures:", server.errors, flush=True)
    print("PASS native external folder, reopen, live child read, old reference, sibling and symlink boundaries", flush=True)

    if not args.before_bridge:
        return
    pairs = []
    variants = [("before", args.before_bridge), ("candidate", args.bridge)]
    for index in range(args.pairs + 1):
        pair = {key: run_probe(probe, bridge, run / f"pair-{index:02}-{key}", fixture, measuring=True)
                for key, bridge in variants[::(-1 if index % 2 else 1)]}
        assert not pair["before"]["stored"] and pair["candidate"]["stored"]
        if index:
            pairs.append(pair)
    keys = ("dispatchMilliseconds", "bridgeMilliseconds", "settledMilliseconds", "netLiveHeapBytes", "visibleControls")
    changes = {key: median(pair["candidate"][key] - pair["before"][key] for pair in pairs) for key in keys}
    save(run / "native.json", dict(before="31c30e7", macOS=platform.mac_ver()[0], arch=platform.machine(),
              fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(), pairs=pairs, pairedMedians=changes))
    print(changes, flush=True)


if __name__ == "__main__":
    main()
