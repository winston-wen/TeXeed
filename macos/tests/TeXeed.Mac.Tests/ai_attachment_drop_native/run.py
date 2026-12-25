#!/usr/bin/env python3
"""Verify Finder and project-sidebar attachment drops with the native bridge."""

import argparse
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import platform
import runpy
from statistics import median
import subprocess
import tempfile
from threading import Thread

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = ROOT / "tests/performance-fixtures/ai-attachment-drop/paths.json"
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
STAMP = "2026-12-06T00:00:00Z"


def save(path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def seed(folder, fixture):
    project, core, home = (folder / name for name in ("Project", "Core", "Home"))
    source = project / fixture["projectFile"]
    outside = folder / fixture["outsideFile"]
    for path in (source, outside):
        path.parent.mkdir(parents=True)
    source.write_bytes(fixture["originalProjectText"].encode())
    outside.write_bytes(fixture["originalOutsideText"].encode())
    (project / fixture["directory"]).mkdir()
    (project / "escape").symlink_to(outside.parent, target_is_directory=True)
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nFixture.\n\\end{document}\n")
    home.mkdir()
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    save(store, dict(ActiveConversationId="fixture", Conversations=[dict(
        Id="fixture", Title="拖放夹具", Draft=fixture["draft"], UpdatedAt=STAMP, Permission=2, Turns=[], Entries=[]
    )]))
    return project, core, home


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--before")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--before-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-attachment-drop")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="drop-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    fixture = json.loads(FIXTURE.read_text())
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    candidate = args.probe or build(ROOT, run / "candidate", "Probe.swift", ("-O", "-j", "4"), foreground=False)
    model = runpy.run_path(str(HERE.parent / "ai_attachment_thumbnails_native/run.py"))["Model"]

    def replay(binary, name, measure=False, server=None):
        folder = run / name
        project, core, home = seed(folder, fixture)
        environment = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
                           CFFIXED_USER_HOME=str(home))
        if server:
            profile = dict(id="drop-fixture", name="Attachment drop fixture", kind="responses",
                           baseUrl=f"http://127.0.0.1:{server.server_port}/v1", model="fixture")
            settings = dict(command="aiConfigure", aiProfile=profile, activateProfile=True)
            reply = subprocess.run([args.bridge.resolve()], input=json.dumps(settings), capture_output=True,
                                   check=True, timeout=15, text=True, env=environment)
            assert json.loads(reply.stdout)["ok"], reply.stdout
        flags = ["--measure"] if measure else []
        result = subprocess.run([binary.resolve(), project, FIXTURE, *flags], env=environment, capture_output=True,
                                timeout=55, text=True)
        (folder / "probe.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            print(result.stderr, flush=True)
            result.check_returncode()
        return json.loads(result.stdout)

    with ThreadingHTTPServer(("127.0.0.1", 0), model) as server:
        server.requests = []
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            functional = replay(candidate, "functional", server=server)
            assert len(server.requests) == 1, len(server.requests)
            payload = json.dumps(server.requests, ensure_ascii=False)
            assert all(fixture[key] in payload for key in ("originalProjectText", "originalOutsideText", "changedProjectText"))
            assert fixture["changedOutsideText"] not in payload
            functional.update({"loopbackRequests": len(server.requests), "immutableUploads": True, "currentProjectFile": True})
            save(run / "functional.json", functional)
        finally:
            server.shutdown()
            thread.join()
    print("PASS native Finder/sidebar, Shift scope, same-name selection, symlink, draft and loopback A1/B1/A2", flush=True)

    if not args.before:
        return
    baseline = args.before_probe
    if baseline is None:
        old = run / "previous"
        old.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.before, str(SOURCE)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", old], input=archive, check=True)
        baseline = build(old, run / "baseline", "Probe.swift", ("-O", "-j", "4", "-D", "AI_ATTACHMENT_DROP_BASELINE"),
                         foreground=False)
    variants = [("before", baseline), ("candidate", candidate)]
    pairs = []
    for index in range(args.pairs + 1):
        pair = {key: replay(binary, f"pair-{index:02}-{key}", measure=True)
                for key, binary in variants[::(-1 if index % 2 else 1)]}
        if index:
            pairs.append(pair)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    fields = ("dispatchMilliseconds", "settledMilliseconds", "netLiveHeapBytes", "visibleControls")
    changes = {key: median(pair["candidate"][key] - pair["before"][key] for pair in pairs) for key in fields}
    save(run / "native.json", dict(before=args.before, macOS=platform.mac_ver()[0], arch=platform.machine(),
              fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(), pairs=pairs, pairedMedians=changes))
    print(changes, flush=True)


if __name__ == "__main__":
    main()
