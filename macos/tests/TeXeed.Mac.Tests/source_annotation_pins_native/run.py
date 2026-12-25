#!/usr/bin/env python3
"""Compare the existing reference-list route with the original AppKit source pin."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
MAIN = "\\documentclass{article}\n\\begin{document}\n甲😀 First sentence.\n\\input{parts/other}\n\\end{document}\n"
OTHER = "% First sentence.\nOther body.\n"
CONVERSATION = "source-annotation-fixture"


def build(root, directory, geometry=False):
    sources = directory / "sources"
    shutil.copytree(root / SOURCES, sources)
    delegate = sources / "AppDelegate.swift"
    app = delegate.read_text()
    first = app.index("@main struct TeXeedMain")
    last = app.index("@MainActor final class AppDelegate")
    app = app[:first] + app[last:]
    app = app.replace("        window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    app += '''
@MainActor extension AppDelegate {
    var probeSourcePinConversationID: String? { ai.currentConversationID }
    func probeOpenSourceForPin(_ path: String) { selectSource(path) }
    func closeProbeTarget() { closeWorkspaceTabs([Self.conversationKey("target")]) }
    var probeStatus: String { state.status }
    func probeAnnotationPair() {
        openAIConversation("target", destination: .base(.right))
        openAIConversation("source-annotation-fixture", destination: .base(.right))
    }
    func probeOpenPinConversation() { openAIConversation("source-annotation-fixture") }
}
'''
    delegate.write_text(app)
    dialog = sources / "AIConversationDialogs.swift"
    code = dialog.read_text()
    point = code.index("super.viewDidAppear()", code.index("final class AIAnnotationEditor"))
    dialog.write_text(code[:point] + "view.window?.alphaValue = 0\n        " + code[point:])
    probe = HERE / ("GeometryProbe.swift" if geometry else "Probe.swift")
    binary = directory / "probe"
    subprocess.run(["swiftc", "-Onone", "-j", "6", "-swift-version", "5", "-parse-as-library",
                    *sorted(sources.glob("*.swift")), probe, "-o", binary], check=True, timeout=150)
    return binary


def seed(directory, bridge, wrapped=False, target=False):
    project = directory / "project"
    (project / "parts").mkdir(parents=True)
    (project / "main.tex").write_bytes(MAIN.encode())
    (project / "parts/other.tex").write_bytes(OTHER.encode())
    home = directory / "settings"
    home.mkdir()
    core = directory / "core"
    books = core / "ai/projects"
    books.mkdir(parents=True)
    notebook = books / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    quote = "First sentence."
    offset = len(MAIN[:MAIN.index(quote)].encode("utf-16-le")) // 2
    source = dict(File="main.tex", StartLine=3, EndLine=3, Offset=offset, Text=quote, Revision=sha256(MAIN.encode()).hexdigest().upper())
    note = dict(Id="legacy-source", Number=1, Title="annotation-probe.tex:3 · 源码批注" if wrapped else "main.tex · 源码批注", Question="原批注甲", State="待提交",
                Selected=True, Sources=[source])
    conversation = dict(Id=CONVERSATION, Title="源码批注", Draft="保留主输入草稿", Permission=2, Turns=[], Entries=[note])
    sessions = [conversation]
    if target:
        sessions.append(dict(Id="target", Title="乙目标", Draft="乙的草稿", Permission=2, Turns=[], Entries=[]))
    notebook.write_text(json.dumps(dict(ActiveConversationId=CONVERSATION, Conversations=sessions), ensure_ascii=False))
    return dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core),
                TEXEED_MAC_BRIDGE=str(bridge), TEXEED_SOURCE_PINS_PROJECT=str(project))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--compare")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/source-annotation-pins")
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--before-probe", type=Path)
    parser.add_argument("--target", action="store_true")
    parser.add_argument("--close-target", action="store_true")
    parser.add_argument("--geometry", action="store_true")
    parser.add_argument("--same-pin", action="store_true", help="Compare the same pin gesture in both builds")
    args = parser.parse_args()
    if args.close_target:
        args.target = True
    if not args.geometry and args.bridge is None:
        parser.error("--bridge is required for the complete workspace probe")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="source-pins-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    before, candidate = args.before_probe, args.candidate_probe
    if args.compare and before is None:
        folder = run / "baseline"
        folder.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.compare, str(SOURCES)), cwd=REPO)
        subprocess.run(["tar", "-x", "-C", folder], input=archive, check=True)
        before = build(folder, run / "build-before")
    if candidate is None:
        candidate = build(REPO, run / "build-candidate", geometry=args.geometry)

    if args.geometry:
        result = subprocess.run([candidate], capture_output=True, text=True, timeout=10)
        (run / "geometry.log").write_text(result.stdout + result.stderr)
        result.check_returncode()
        print(result.stdout, end="")
        return

    binaries = [("candidate", candidate.resolve(), args.bridge.resolve())]
    if before:
        binaries.insert(0, ("before", before.resolve(), (args.baseline_bridge or args.bridge).resolve()))
    data = {"beforeRevision": args.compare, "warmupPairs": int(bool(before)), "before": [], "candidate": []}
    for index in range(args.samples + data["warmupPairs"]):
        for label, probe, bridge in binaries if index % 2 == 0 else list(reversed(binaries)):
            folder = run / f"{label}-{index}"
            env = seed(folder, bridge, target=args.target)
            result = subprocess.run([probe, *(["--target"] if args.target else []), *(["--close-target"] if args.close_target else []), "--before" if label == "before" and not args.same_pin else "--native"],
                                    capture_output=True, text=True, env=env, timeout=30)
            (folder / "appkit.log").write_text(result.stdout + result.stderr)
            if result.returncode:
                raise RuntimeError(result.stderr or result.stdout)
            if index >= data["warmupPairs"]:
                data[label].append(json.loads(result.stdout))
    if args.same_pin:
        env = seed(run / "wrapped", args.bridge.resolve(), wrapped=True)
        result = subprocess.run([candidate, "--wrapped"], capture_output=True, text=True, env=env, timeout=30)
        if result.returncode:
            raise RuntimeError(result.stderr or result.stdout)
        data["wrapped"] = json.loads(result.stdout)
        assert abs(data["wrapped"]["popupHeight"] - 169.25) < 1
    (run / "native.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    print("PASS cold native source pin, real tab selection, focus, confirmation and original stored draft")


if __name__ == "__main__":
    main()
