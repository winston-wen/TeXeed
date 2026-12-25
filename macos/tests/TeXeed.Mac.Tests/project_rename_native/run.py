#!/usr/bin/env python3
"""Drive the actual native rename menu and naming sheet while the loopback model is responding."""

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
from time import monotonic, sleep

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURES = {
    "main.tex": "\\documentclass{article}\n\\begin{document}Test.\\end{document}\n",
    "side.md": "# Notes\n\n| Item | Value |\n| --- | --- |\n| sample | 5 |\n",
    "occupied.md": "# Existing file\n",
}


def build(folder, baseline):
    sources = folder / "sources"
    if baseline:
        archive = subprocess.check_output(mac_history.archive(baseline, str(SWIFT)), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", folder], input=archive, check=True)
        (folder / SWIFT).rename(sources)
    else:
        shutil.copytree(ROOT / SWIFT, sources)
    delegate = sources / "AppDelegate.swift"
    original = delegate.read_text()
    start = original.index("@main struct TeXeedMain")
    end = original.index("@MainActor final class AppDelegate")
    code = original[:start] + original[end:]
    code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    code = code.replace("        window.makeKeyAndOrderFront(nil)\n", "", 1)
    code = code.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "", 1)
    delegate.write_text(code + """
extension AppDelegate {
    func renameProbeWorkspace() -> (Workspace, WorkspaceView) { (state, workspace) }
    func renameProbeOpenAI() { openAIConversation("fixture") }
}
""")
    workspace = sources / "WorkspaceView.swift"
    code = workspace.read_text()
    popup = "            press.menu?.popUp(positioning: nil, at: press.point, in: self)"
    assert code.count(popup) == 1
    workspace.write_text(code.replace(popup, "            RenameProbe.capturedFileMenu = press.menu") + """
extension SidebarTable {
    func renameProbePointer(_ event: NSEvent) -> Bool { handleProjectContext(event) }
}
extension WorkspaceView {
    func renameProbeFilePointer(_ event: NSEvent) -> Bool { table.renameProbePointer(event) }
}
""")
    executable = folder / "ProjectRenameProbe"
    with (folder / "build.log").open("w") as output:
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j", "4",
                        *sorted(sources.glob("*.swift")), HERE / "Probe.swift", "-o", executable],
                       stdout=output, stderr=output, check=True, timeout=210)
    return executable


def exercise(folder, executable, bridge, baseline):
    project = folder / "project"
    project.mkdir(parents=True)
    for name, content in FIXTURES.items():
        (project / name).write_bytes(content.encode())
    original_times = {name: (project / name).stat().st_mtime_ns for name in FIXTURES}
    home = folder / "home"
    records = home / "ai/projects"
    records.mkdir(parents=True)
    notebook = records / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    notebook.write_text(json.dumps(dict(ActiveConversationId="fixture", Conversations=[
        dict(Id="fixture", Title="重命名对照", Permission=2),
    ]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    requests = []

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self, content, kind):
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        def do_GET(self):
            self.respond(b'{"data":[{"id":"fixture"}]}', "application/json")

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            requests.append(payload)
            (folder / "request.json").write_text(json.dumps(payload, ensure_ascii=False))
            deadline = monotonic() + 20
            while not (folder / "release").exists():
                if monotonic() >= deadline:
                    self.send_error(400, "The local rename probe did not release its request")
                    return
                sleep(0.01)
            message = dict(type="message", role="assistant", content=[dict(type="output_text", text="回环答复完成。")])
            event = dict(type="response.completed", response=dict(output=[message]))
            self.respond(("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode(), "text/event-stream")

    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        base = f"http://127.0.0.1:{server.server_port}/v1"
        (home / "ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="fixture", Profiles=[
            dict(Id="fixture", Kind="responses", Name="Rename fixture", BaseUrl=base, Model="fixture", ReasoningEffort="")
        ])))
        try:
            flags = ["--baseline"] if baseline else []
            proc = subprocess.run([executable, "--probe", project, folder, *flags], env=env, capture_output=True, text=True, timeout=35)
            (folder / "appkit.log").write_text(proc.stdout + proc.stderr)
            if proc.returncode:
                raise RuntimeError(proc.stdout + proc.stderr)
        finally:
            server.shutdown()
            worker.join()
    assert len(requests) == 1 and "请等待重命名对照。" in json.dumps(requests[0], ensure_ascii=False)
    persisted = json.loads(notebook.read_text())["Conversations"][0]
    assert persisted["Draft"] == "仍未发送的独立草稿。" and len(persisted["Turns"]) == 1
    assert {path.name: path.read_bytes() for path in project.iterdir() if path.is_file()} == {
        name: value.encode() for name, value in FIXTURES.items()
    }
    assert {name: (project / name).stat().st_mtime_ns for name in FIXTURES} == original_times
    return dict(json.loads(proc.stdout.splitlines()[-1]), preservedModificationTimes=True,
                fixtureSHA256={name: sha256(value.encode()).hexdigest() for name, value in FIXTURES.items()})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--baseline")
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/project-rename-native")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="rename-", dir=args.output.resolve()))
    print("Evidence:", folder, flush=True)
    if args.pairs:
        if not (args.baseline and args.baseline_probe and args.baseline_bridge and args.probe):
            parser.error("--pairs needs a baseline revision and both previously built probes and bridges")
        builds = [("baseline", args.baseline_probe.resolve(), args.baseline_bridge.resolve()),
                  ("candidate", args.probe.resolve(), args.bridge.resolve())]
        pairs = []
        for index in range(args.pairs + 1):
            pair = {}
            for label, executable, bridge in builds[::(-1 if index % 2 else 1)]:
                pair[label] = exercise(folder / f"{index:02}-{label}", executable, bridge, label == "baseline")
            assert pair["baseline"]["idleSheetControls"] == pair["candidate"]["idleSheetControls"]
            assert pair["baseline"]["busyMenuItems"] == pair["candidate"]["busyMenuItems"]
            if index:
                pairs.append(pair)
        report = dict(baseline=args.baseline, warmupPairs=1, pairs=pairs)
        (folder / "pairs.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        return
    executable = args.probe.resolve() if args.probe else build(folder, args.baseline)
    if args.build_only:
        print(executable)
        return
    result = exercise(folder / "sample", executable, args.bridge.resolve(), bool(args.baseline))
    (folder / "native.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
