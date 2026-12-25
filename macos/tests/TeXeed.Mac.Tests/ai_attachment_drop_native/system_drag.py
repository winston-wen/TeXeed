#!/usr/bin/env python3
"""Drive a true cross-process macOS file drop in an isolated, briefly visible window pair."""

import argparse
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import shutil
import subprocess
import tempfile
from threading import Thread
import time

from external_directory import DirectoryModel, call, output_items
from run import FIXTURE, HERE, ROOT, STAMP, save

DIRECTORY_FIXTURE = FIXTURE.with_name("external-directory.json")
DRAFT = "保留草稿并验证系统拖放。"


class DropModel(DirectoryModel):
    def tools(self, payload):
        facts = output_items(payload)
        if not facts:
            return [call("attachments", "list_attachments", offset=0, limit=10)]
        if "directory" not in facts:
            project, snapshot, directory = facts["attachments"]["items"]
            assert (project["reference_kind"], snapshot["reference_kind"], directory["reference_kind"]) == ("file", None, "directory")
            return [
                call("project", "read_attachment", handle=project["handle"], offset=0, max_chars=200),
                call("snapshot", "read_attachment", handle=snapshot["handle"], offset=0, max_chars=200),
                call("directory", "list_attachment_directory", handle=directory["handle"], offset=0, limit=10),
            ]
        if "child" not in facts:
            child, = facts["directory"]["entries"]
            assert child["name"] == self.server.fixture["file"], child
            return [call("child", "read_attachment", handle=child["handle"], offset=0, max_chars=200)]
        fixtures = self.server.fixture
        assert (facts["project"]["content"], facts["project"]["live_reference"]) == (fixtures["changedProjectText"], True)
        assert facts["snapshot"]["content"] == fixtures["originalOutsideText"]
        assert (facts["child"]["content"], facts["child"]["live_reference"]) == (fixtures["changedText"], True)
        return [self.answer("系统拖放附件已读取。")]


def compile_probes(target):
    target.mkdir(parents=True)
    driver = target / "SystemDrag"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(HERE / "SystemDrag.swift"),
                    "-o", driver], check=True)
    source = target / "SystemAttachmentSource.app/Contents"
    (source / "MacOS").mkdir(parents=True)
    shutil.copy2(driver, source / "MacOS/SystemDrag")
    (source / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier="org.texeed.SystemAttachmentSource",
        CFBundleExecutable="SystemDrag", CFBundlePackageType="APPL")))

    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    destination = build(ROOT, target / "destination", "SystemDestination.swift", ("-O", "-j", "4"), foreground=False)
    info = destination.parents[1] / "Info.plist"
    values = plistlib.loads(info.read_bytes())
    values["CFBundleIdentifier"] = "org.texeed.SystemAttachmentDestination"
    info.write_bytes(plistlib.dumps(values))


def ready(path, children):
    until = time.monotonic() + 10
    while not path.exists():
        assert all(child.poll() is None for child in children), "A probe window exited before becoming ready"
        if time.monotonic() >= until:
            raise TimeoutError(f"No readiness record from {path.name}")
        time.sleep(0.025)


def run_window_test(build, folder, environment):
    driver = build / "SystemDrag"
    source = build / "SystemAttachmentSource.app/Contents/MacOS/SystemDrag"
    destination = build / "destination/MarkdownLiveProbe.app/Contents/MacOS/MarkdownLiveProbe"
    subprocess.run([driver, "preflight", folder], check=True, timeout=5)
    hid = subprocess.check_output(["/usr/sbin/ioreg", "-r", "-c", "IOHIDSystem", "-d", "1"], text=True)
    idle = re.search(r'"HIDIdleTime"\s*=\s*(\d+)', hid)
    assert idle and int(idle.group(1)) >= 8_000_000_000, "Physical input was active. Window test skipped."
    with (folder / "source.log").open("w") as source_log, (folder / "destination.log").open("w") as destination_log:
        children = []
        try:
            children.append(subprocess.Popen([destination, folder], env=environment, stdout=destination_log, stderr=subprocess.STDOUT))
            ready(folder / "destination.json", children)
            children.append(subprocess.Popen([source, "source", folder], env=environment, stdout=source_log, stderr=subprocess.STDOUT))
            ready(folder / "source.json", children)
            subprocess.run([driver, "drive", folder], check=True, timeout=17)
        finally:
            (folder / "stop").touch()
            for child in children:
                if child.poll() is None:
                    child.terminate()
            for child in children:
                try:
                    child.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()


def verify_notebook(bridge, env, project, fixture, directory):
    def run_bridge(command, **properties):
        result = subprocess.run([bridge], input=json.dumps(dict(command=command, **properties)), env=env,
                                text=True, capture_output=True, check=True, timeout=24)
        reply = json.loads(result.stdout)
        assert reply["ok"], reply
        return reply["result"]

    query = dict(root=str(project), conversationId="fixture")
    deadline = time.monotonic() + 8
    while True:
        book = run_bridge("aiNotebook", **query)
        conversation = next(value for value in book["conversations"] if value["id"] == "fixture")
        attachments = conversation["attachments"]
        if len(attachments) >= 3:
            break
        assert time.monotonic() < deadline, "Three drops were not durably stored"
        time.sleep(0.03)
    assert conversation["draft"] == DRAFT
    assert [item["kind"] for item in attachments] == ["reference", "upload", "reference"]
    assert [item["isFolder"] for item in attachments] == [False, False, True]
    assert attachments[0]["rows"][0]["referencePath"] == fixture["projectFile"]
    assert attachments[1]["rows"][0].get("referencePath") is None and attachments[1]["name"] == "notes.txt"
    assert attachments[2]["rows"][0]["referencePath"] == directory.as_posix() + "/"
    (project / fixture["projectFile"]).write_bytes(fixture["changedProjectText"].encode())
    (project.parent / fixture["outsideFile"]).write_bytes(fixture["changedOutsideText"].encode())
    (directory / fixture["file"]).write_bytes(fixture["changedText"].encode())
    with ThreadingHTTPServer(("127.0.0.1", 0), DropModel) as server:
        server.fixture, server.requests, server.errors = fixture, [], []
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            profile = dict(id="system-drop", name="System drop fixture", kind="responses",
                           baseUrl=f"http://127.0.0.1:{server.server_port}/v1", model="fixture")
            run_bridge("aiConfigure", aiProfile=profile, activateProfile=True)
            result = run_bridge("aiSend", **query, text=DRAFT, profileId="system-drop")
            saved = next(value for value in result["conversations"] if value["id"] == "fixture")
            assert saved["turns"][-1]["answer"] == "系统拖放附件已读取。", server.errors
            assert len(server.requests) == 4 and not server.errors
            wire = json.dumps(server.requests, ensure_ascii=False)
            assert fixture["changedOutsideText"] not in wire and fixture["unattachedText"] not in wire
            assert all(fixture[key] in wire for key in ("changedProjectText", "originalOutsideText", "changedText"))
            return dict(requests=len(server.requests), projectReference=fixture["changedProjectText"],
                        outsideSnapshot=fixture["originalOutsideText"], outsideDirectory=fixture["changedText"])
        finally:
            server.shutdown()
            worker.join()


def run(build, executable, folder):
    runtime = folder / "runtime"
    shutil.copytree(executable.resolve().parent, runtime)
    bridge = runtime / executable.name
    fixture = json.loads(FIXTURE.read_text()) | json.loads(DIRECTORY_FIXTURE.read_text())
    project, home, core = (folder / name for name in ("project", "home", "core"))
    home.mkdir()
    inside = project / fixture["projectFile"]
    outside = folder / fixture["outsideFile"]
    directory = folder / fixture["folder"]
    for path, key in ((inside, "originalProjectText"), (outside, "originalOutsideText"),
                      (directory / fixture["file"], "originalText"), (outside.parent / fixture["unattachedFile"], "unattachedText")):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(fixture[key].encode())
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nFixture.\n\\end{document}\n")
    save(folder / "source-files.json", list(map(str, (inside, outside, directory))))
    notebook = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.parent.mkdir(parents=True)
    save(notebook, dict(ActiveConversationId="fixture", Conversations=[dict(
        Id="fixture", Title="系统拖放", Draft=DRAFT, UpdatedAt=STAMP, Permission=2, Turns=[], Entries=[])]))
    environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))
    run_window_test(build, folder, environment)
    observed = json.loads((folder / "received.json").read_text())
    assert len(observed) == 3 and all(item["shift"] and len(item["items"]) == 1 for item in observed), observed
    received = [event["items"][0] for event in observed]
    assert [item["kind"] for item in received] == ["reference", "upload", "reference"], received
    assert [Path(item["path"]) for item in received] == [inside, outside, directory], received
    loopback = verify_notebook(bridge, environment, project, fixture, directory)
    driver = json.loads((folder / "driver.json").read_text())
    observed = [dict(shift=event["shift"], modifierFlags=event["modifierFlags"], kind=item["kind"],
                     path=Path(item["path"]).relative_to(folder).as_posix()) for event, item in zip(observed, received)]
    save(folder / "system-drop.json", dict(distinctProcesses=driver["sourcePID"] != driver["destinationPID"],
        source="AppKit NSURL dragging session", copyOperations=[entry["sourceResult"]["operation"] for entry in driver["drags"]],
        modifierBeforeDrag=[entry["shiftVisibleToQuartzBeforeMouseDown"] for entry in driver["drags"]],
        destination=observed, durableEntries=3, draftPreserved=True, loopback=loopback))
    print("PASS real cross-process NSURL drag: Shift project reference, external snapshot, external directory", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-system-attachment-drop")
    args = parser.parse_args()
    build = args.build.resolve()
    if args.prepare_only:
        compile_probes(build)
    else:
        if not args.bridge:
            parser.error("--bridge is required for the window test")
        args.output.mkdir(parents=True, exist_ok=True)
        evidence = Path(tempfile.mkdtemp(prefix="system-", dir=args.output.resolve()))
        print("Evidence:", evidence, flush=True)
        run(build, args.bridge, evidence)
