"""Run AppKit AI settings using two local Magpie model directories."""

from argparse import ArgumentParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from threading import Lock, Thread
import time


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def build(sources, target):
    staging = target.parent / "sources"
    staging.mkdir(parents=True, exist_ok=True)
    for original in sources.glob("*.swift"):
        shutil.copyfile(original, staging / original.name)
    delegate = staging / "AppDelegate.swift"
    code = delegate.read_text()
    replacements = {
        "@main struct TeXeedMain": "struct TeXeedMain",
        "window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)": "window.orderFront(nil)",
        "        window.center()\n": "",
    }
    for original, replacement in replacements.items():
        if original not in code:
            raise RuntimeError(f"Update offscreen welcome fixture for {original!r}")
        code = code.replace(original, replacement, 1)
    delegate.write_text(code)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    *sorted(staging.glob("*.swift")), HERE / "Probe.swift", "-o", target], check=True)


def run(binary, bridge, output, historical=False, measure=False):
    output.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="settings-models-", dir=output))
    store = root / "ai"
    store.mkdir()
    key = Lock()
    counts = {"a": 0, "b": 0}

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            parts = self.path.strip("/").split("/")
            channel, *route = parts
            if channel not in counts:
                self.send_error(404)
                return
            marker = None
            if route == ["api", "hello"]:
                payload = {"name": "magpie", "version": "local-fixture"}
            elif route == ["v1", "models"]:
                with key:
                    counts[channel] += 1
                    marker = f"{channel}-{counts[channel]}"
                    (root / marker).touch()
                deadline = time.monotonic() + 7
                while (root / f"hold-{channel}").exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                payload = {"data": [
                    {"id": f"{channel}-first", "reasoning_levels": ["low", "high"]},
                    {"id": f"{channel}-second", "reasoning_levels": ["low", "high"]},
                ]}
            else:
                self.send_error(404)
                return
            result = json.dumps(payload).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(result)))
            self.end_headers()
            try:
                self.wfile.write(result)
                if marker:
                    (root / f"{marker}-done").touch()
            except (BrokenPipeError, ConnectionResetError):
                pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        profiles = [
            dict(Id=channel, Name=f"目录 {channel.upper()}", Model=f"{channel}-second",
                 ReasoningEffort="high", Kind="magpie",
                 BaseUrl=f"http://127.0.0.1:{server.server_port}/{channel}/v1")
            for channel in counts
        ]
        (store / "mac-profiles.json").write_text(json.dumps(dict(Profiles=profiles, ActiveProfileId="a")))
        settings_home = root / "mac-home"
        settings_home.mkdir()
        env = dict(os.environ, TEXEED_HOME=str(root), CFFIXED_USER_HOME=str(settings_home),
                   TEXEED_MAC_BRIDGE=str(bridge))
        worker = Thread(target=server.serve_forever, kwargs={"poll_interval": 0.03}, daemon=True)
        worker.start()
        try:
            arguments = [binary, "--probe", root]
            if historical:
                arguments.append("--historical")
            if measure:
                arguments.append("--measure")
            result = subprocess.run(arguments, env=env, capture_output=True, text=True, timeout=25)
            print(result.stdout, end="")
            print(result.stderr, end="")
            print(f"Requests {counts}", flush=True)
            result.check_returncode()
        finally:
            server.shutdown()
            worker.join()
    if measure:
        return json.loads(next(line for line in result.stdout.splitlines() if line.startswith("{")))
    return root


def compare(baseline, candidate, bridge, output, report):
    samples = []
    configurations = [("baseline", baseline, True), ("candidate", candidate, False)]
    for index in range(8):
        order = configurations[::(-1 if index % 2 else 1)]
        pair = {name: run(binary, bridge, output, historical, measure=True)
                for name, binary, historical in order}
        if index:
            samples.append(pair)
    metadata = {
        "baseline": "6cb14d2",
        "processor": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "system": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
        "settingsPoints": [890, 680],
        "loopback": "two isolated Magpie directories, same Runtime, one warmup and seven alternating pairs",
    }
    report.parent.mkdir(parents=True, exist_ok=True)
    report.write_text(json.dumps({"environment": metadata, "samples": samples}, indent=2) + "\n")


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--sources", type=Path, default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/settings-models")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument("--historical", action="store_true")
    parser.add_argument("--measure", action="store_true")
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--measure-output", type=Path)
    options = parser.parse_args()
    if bool(options.baseline_binary) != bool(options.measure_output):
        parser.error("--baseline-binary and --measure-output must be used together")
    binary = options.binary or options.output / "build" / "SettingsModelsProbe"
    if not options.binary or options.compile_only:
        build(options.sources, binary)
    if options.baseline_binary:
        compare(options.baseline_binary.resolve(), binary.resolve(), options.bridge.resolve(), options.output, options.measure_output)
    elif not options.compile_only:
        run(binary.resolve(), options.bridge.resolve(), options.output, options.historical, options.measure)
