#!/usr/bin/env python3
"""Check the actual AppKit history activation in the project window."""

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
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(folder, revision):
    folder.mkdir()
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SWIFT)), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", folder], input=archive, check=True)
    else:
        shutil.copytree(ROOT / SWIFT, folder / SWIFT)
    source = folder / SWIFT / "AppDelegate.swift"
    code = source.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
    code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    code = code.replace("        window.makeKeyAndOrderFront(nil)\n", "", 1)
    code = code.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "", 1)
    source.write_text(code + """
extension AppDelegate {
    var probeWorkspace: WorkspaceView { workspace }
    var historyPane: AIHistoryView { aiHistoryPane }
    func showHistory() { openAIHistory() }
    func openProbe(_ id: String) { openAIConversation(id) }
    func recentProbe(_ id: String) {
        let item = NSMenuItem()
        item.representedObject = id
        openRecentAIConversation(item)
    }
}
""")
    executable = folder / "HistoryActivation"
    log = folder / "build.log"
    with log.open("w") as output:
        result = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-whole-module-optimization",
                                 *sorted(source.parent.glob("*.swift")), HERE / "Activation.swift", "-o", executable],
                                stdout=output, stderr=output, timeout=220)
    if result.returncode:
        raise RuntimeError(log.read_text())
    return executable


def sample(program, bridge, folder, search_control=False):
    run = Path(tempfile.mkdtemp(dir=folder.resolve()))
    root = run / "project"
    root.mkdir()
    file = root / "main.tex"
    file.write_text(r"\documentclass{article}\begin{document}History\end{document}")
    home = run / "home"
    store = home / "ai/projects"
    store.mkdir(parents=True)
    book = store / (sha256(str(root).upper().encode()).hexdigest().upper() + ".json")
    rows = json.loads((HERE / "fixture.json").read_bytes())
    for i in (0, 1, 2, 3, 6, 7, 8):
        rows[i]["Draft"] = f"Draft {i}"
    book.write_text(json.dumps(dict(ActiveConversationId="fixture-0", Conversations=rows)))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    flags = ["--search-control"] if search_control else []
    result = subprocess.run([program, "--probe", file, *flags], env=env, text=True, capture_output=True, timeout=50)
    (run / "log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stderr[-1200:])
    saved = json.loads(book.read_bytes())["Conversations"]
    assert {c["Id"]: c["Draft"] for c in saved} == {c["Id"]: c["Draft"] for c in rows}
    return json.loads(result.stdout.splitlines()[-1])["steps"]


def verify(steps):
    expected = [
        ("arrow", "right", None), ("wheel", "right", 2), ("single", "right", 1),
        ("other", "left", 0), ("recent", "right", 3), ("large", "left", 6),
        ("compact", "left", 7), ("largeRecent", "left", 8),
    ]
    assert len(steps) == len(expected)
    titles = {row["Id"]: row["Title"] for row in json.loads((HERE / "fixture.json").read_bytes())}
    for step, (action, side, target) in zip(steps, expected):
        if action not in ("recent", "largeRecent"):
            assert step["initial"] == titles[f"fixture-{1 if target is None else target}"], step
        assert step["action"] == action and step["firstPane"] == "left", step
        key = "texeed://ai-history" if target is None else f"texeed://ai/fixture-{target}"
        assert step[side] == key, step
        if action == "other":
            assert step["right"] == "texeed://ai-history", step
        if action in ("single", "wheel", "arrow"):
            assert step["left"] == "texeed://ai/fixture-0", step
        assert step["focus"] == step["activationFocus"] == ("下一页" if target is None else "window"), step
        assert step["returnPage"] == ("2" if action in ("arrow", "wheel") else "1"), step
        assert step["headerFocused"], step


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--baseline", default="5dc1b0b1")
    parser.add_argument("--existing", type=Path)
    parser.add_argument("--search-control", action="store_true")
    parser.add_argument("--pairs", type=int, default=5)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(dir=args.output.resolve()))
    print(work, flush=True)
    binaries = {label: args.existing / label / "HistoryActivation" if args.existing else build(work / label, revision)
                for label, revision in [("before", args.baseline), ("after", None)]}
    pairs = []
    for i in range(args.pairs + 1):
        pair = {}
        for label in (list(binaries) if i % 2 else list(reversed(binaries))):
            steps = sample(binaries[label], args.bridge, work, args.search_control)
            if label == "after":
                verify(steps)
            pair[label] = steps
        if i:
            pairs.append(pair)
            (work / "report.json").write_text(json.dumps(pairs, ensure_ascii=False, indent=2) + "\n")
        print("pair", i, flush=True)
