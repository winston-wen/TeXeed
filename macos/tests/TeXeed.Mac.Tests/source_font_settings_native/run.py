#!/usr/bin/env python3
"""Replay source font settings in an offscreen AppKit session and a fresh process."""

import argparse
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(tree, destination):
    code = destination / "sources"
    shutil.copytree(tree / SWIFT, code)
    delegate = code / "AppDelegate.swift"
    original = delegate.read_text()
    original = original.replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
    original = original.replace("        window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)",
                                "        window.orderBack(nil)", 1)
    original = original.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "", 1)
    original = original.replace(
        "private let defaults = UserDefaults.standard",
        'private let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TEXEED_FONT_PROBE_DEFAULTS"]!)!',
        1,
    )
    original += "\nextension AppDelegate { func fontProbeSelectSource(_ path: String) { selectSource(path) } }\n"
    delegate.write_text(original)
    executable = destination / "TeXeedFontSettingsProbe"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    *map(str, sorted(code.glob("*.swift"))), HERE / "Probe.swift", "-o", executable], check=True)
    return executable


def fixture(path, mode):
    project = path / "Project"
    project.mkdir()
    matching = "123 Wiii 😀 中 A\r\n第二行 456 Wiii\r\n末行 789"
    content = (matching + "\r\n").encode() if mode == "--verify" else ("123\r\n" * 120).encode()
    (project / "main.tex").write_bytes(
        b"\\documentclass{article}\r\n\\begin{document}\r\n" + content + b"\\end{document}\r\n")
    (project / "cached.tex").write_bytes(content)
    (project / "notes.md").write_bytes(content.replace(b"\r\n", b"\r\n\r\n"))
    return project


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/source-font-preferences/native")
    parser.add_argument("--baseline", default="7383fe3")
    parser.add_argument("--measure", type=int, default=0)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    current = build(ROOT, run / "candidate")

    def sample(binary, folder, mode, *, restart=False):
        if not restart:
            folder.mkdir()
            (folder / "home").mkdir()
            fixture(folder, mode)
            (folder / "suite").write_text("org.texeed.fontprobe." + uuid.uuid4().hex)
        env = dict(os.environ, CFFIXED_USER_HOME=str(folder / "home"), TEXEED_HOME=str(folder / "core"),
                   TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), TEXEED_FONT_PROBE_DEFAULTS=(folder / "suite").read_text())
        result = subprocess.run([binary, "--probe", folder / "Project", mode], env=env, text=True,
                                capture_output=True, timeout=35)
        (folder / f"{mode[2:]}.log").write_text(result.stderr + result.stdout)
        print(result.stderr + result.stdout, end="", flush=True)
        result.check_returncode()
        return result.stdout

    sample(current, run / "functional", "--verify")
    sample(current, run / "functional", "--reopen", restart=True)
    if args.measure:
        previous = run / "previous"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.baseline, str(SWIFT)), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", previous], input=archive, check=True)
        baseline = build(previous, run / "baseline")
        pairs = []
        baseline_mode = "--baseline-font" if (previous / SWIFT / "SourceFontPreferences.swift").exists() else "--baseline"
        variants = [("before", baseline, baseline_mode), ("candidate", current, "--measure")]
        for index in range(args.measure + 1):
            pair = {}
            for name, binary, mode in variants[::(-1 if index % 2 else 1)]:
                pair[name] = json.loads(sample(binary, run / f"{index:02}-{name}", mode).splitlines()[-1])
            if index:
                pairs.append(pair)
        (run / "performance.json").write_text(json.dumps(pairs, indent=2) + "\n")


if __name__ == "__main__":
    main()
