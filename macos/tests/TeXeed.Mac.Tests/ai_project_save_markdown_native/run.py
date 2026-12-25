#!/usr/bin/env python3
"""Run the native cell and the normal AppDelegate project-save callback offscreen."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import plistlib
import shutil
from statistics import median
import subprocess
from tempfile import mkdtemp

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = b"\xef\xbb\xbf" + (
    "# 保存同一份单元格\r\n\r\n"
    "| 名称 | 说明 |\r\n"
    "| --- | --- |\r\n"
    "| A11 | Alpha |\r\n"
    "| A21 | Beta |\r\n\r\n"
    "尾段。\r\n"
).encode()
ADAPTER = """
extension AppDelegate {
    func fixtureOpenMarkdown(_ path: String) {
        configureWindow()
        connect()
        state.livePreview = false
        state.open(path)
    }

    var fixtureWorkspace: WorkspaceView { workspace }
    var fixtureState: Workspace { state }

    func fixtureSaveTool(_ request: AIProjectToolRequest) async throws -> AIProjectToolReply {
        guard let tool = implicitAI.onProjectTool else { throw BridgeError(message: "Missing normal project tool handler") }
        return try await tool(request)
    }
}
"""


def build(source, folder):
    files = folder / "sources"
    shutil.copytree(source, files)
    delegate = files / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1) + ADAPTER)
    app = folder / "MarkdownSaveToolProbe.app"
    binary = app / "Contents/MacOS/MarkdownSaveToolProbe"
    binary.parent.mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.MarkdownSaveToolProbe", "CFBundleExecutable": binary.name, "CFBundlePackageType": "APPL"
    }))
    shutil.copytree(ROOT / "prototypes/ai-chat-v02/vendor/katex", app / "Contents/Resources/katex")
    with (folder / "compile.log").open("w") as log:
        subprocess.run(["swiftc", "-swift-version", "5", "-O", "-j", "4", "-parse-as-library",
                        *map(str, sorted(files.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(binary)],
                       stdout=log, stderr=log, cwd=ROOT, check=True)
    return binary


def trial(binary, bridge, wrapped, folder, mode):
    folder.mkdir(parents=True)
    document = folder / "notes.md"
    document.write_bytes(FIXTURE)
    home = folder / "user"
    home.mkdir()
    gate = folder / "gate"
    gate.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
               TEXEED_MAC_BRIDGE=str(wrapped), TEXEED_CELL_SAVE_GATE=str(gate), TEXEED_CELL_SAVE_BRIDGE=str(bridge))
    result = subprocess.run([binary, document, gate, mode], env=env, capture_output=True, text=True, timeout=22)
    (folder / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stderr + result.stdout)
    observed = json.loads(result.stdout)
    assert json.loads((gate / "entered.json").read_text()) == {"value": "A11-保存"}
    assert (gate / "bridge-save").exists() == (mode != "baseline")
    assert document.read_bytes() == (FIXTURE if mode == "baseline" else FIXTURE.replace(b"A11", "A11-保存".encode()))
    return observed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline", default="eba860b")
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--cases", choices=["baseline", "candidate"], nargs="*", default=["baseline", "candidate"])
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    if args.pairs < 0 or (not args.cases and not args.pairs):
        parser.error("select functional cases or positive timing pairs")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(mkdtemp(prefix="markdown-save-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    wrapped = run / "bridge-gate"
    wrapped.write_bytes((HERE / "cell_gate.py").read_bytes())
    wrapped.chmod(0o700)
    bridge = args.bridge.resolve()

    baseline, candidate = args.baseline_probe, args.candidate_probe
    with ThreadPoolExecutor(max_workers=2) as pool:
        tasks = {}
        if not baseline and ("baseline" in args.cases or args.pairs):
            before = run / "prior"
            before.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.baseline, SOURCE), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", before], input=archive, check=True)
            tasks["baseline"] = pool.submit(build, before / SOURCE, run / "baseline-build")
        if not candidate and ("candidate" in args.cases or args.pairs):
            tasks["candidate"] = pool.submit(build, ROOT / SOURCE, run / "candidate-build")
        if "baseline" in tasks:
            baseline = tasks["baseline"].result()
        if "candidate" in tasks:
            candidate = tasks["candidate"].result()

    evidence = [trial(baseline if mode == "baseline" else candidate, bridge, wrapped, run / mode, mode)
                for mode in args.cases]
    if evidence:
        (run / "functional.json").write_text(json.dumps(evidence, indent=2, ensure_ascii=False) + "\n")
        print(evidence, flush=True)
    if args.pairs:
        variants = [("baseline", baseline), ("candidate", candidate)]
        rows = []
        for pair in range(args.pairs + 1):
            for variant, binary in variants if pair % 2 == 0 else reversed(variants):
                result = trial(binary, bridge, wrapped, run / f"round-{pair}-{variant}", "settled")
                if pair:
                    rows.append(dict(pair=pair, variant=variant, **result))
        metrics = ("replyMilliseconds", "settledMilliseconds", "heapDeltaBytes", "visibleControls")
        changes = {
            metric: median(next(row[metric] for row in rows if row["pair"] == i and row["variant"] == "candidate") -
                           next(row[metric] for row in rows if row["pair"] == i and row["variant"] == "baseline")
                           for i in range(1, args.pairs + 1))
            for metric in metrics
        }
        summary = dict(baseline=args.baseline, fixtureBytes=len(FIXTURE), fixtureSHA256=sha256(FIXTURE).hexdigest(),
                       deltas=changes, samples=rows)
        (run / "performance.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
        print(changes, flush=True)


if __name__ == "__main__":
    main()
