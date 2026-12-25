#!/usr/bin/env python3
"""Check the actual AppKit double click and native rename of a background AI conversation tab."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
from statistics import median
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")
ORIGINAL = "Original synthetic title"
RENAMED = "Renamed synthetic title"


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
    var renameProbeWorkspace: WorkspaceView { workspace }
    func renameProbeOpen(_ id: String) { openAIConversation(id) }
    func renameProbePersist() { persistView() }
    func renameProbeFlush() async throws {
        for controller in aiControllers { try await controller.flushForHistory() }
    }
}
""")
    executable = folder / "ConversationTabRenameProbe"
    log = folder / "build.log"
    with log.open("w") as output:
        result = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j", "4",
                                 *sorted(source.parent.glob("*.swift")), HERE / "Probe.swift", "-o", executable],
                                stdout=output, stderr=output, timeout=220)
    if result.returncode:
        raise RuntimeError(log.read_text())
    return executable


def sample(folder, executable, bridge, *, baseline=False, measure=False):
    root = folder / "project"
    root.mkdir(parents=True)
    file = root / "main.tex"
    content = b"\\documentclass{article}\n\\begin{document}Conversation title fixture.\\end{document}\n"
    file.write_bytes(content)
    home = folder / "home"
    store = home / "ai/projects"
    store.mkdir(parents=True)
    book = store / (sha256(str(root).upper().encode()).hexdigest().upper() + ".json")
    book.write_text(json.dumps(dict(ActiveConversationId="left", Conversations=[
        dict(Id="left", Title=ORIGINAL, Draft="Preserved draft left", Permission=0),
        dict(Id="target", Title=ORIGINAL, Draft="Preserved draft", Permission=0),
        dict(Id="right", Title="Visible neighbor", Draft="Neighbor draft", Permission=0),
    ])))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()))

    def probe(flags, output):
        result = subprocess.run([executable, "--probe", file, *flags], env=env, capture_output=True, text=True, timeout=35)
        (folder / output).write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return json.loads(result.stdout.splitlines()[-1])

    flags = ["--baseline"] if baseline else []
    if measure:
        flags.append("--measure")
    report = probe(flags, "appkit.log")
    saved = {record["Id"]: record for record in json.loads(book.read_text())["Conversations"]}
    assert saved["target"]["Title"] == (ORIGINAL if baseline or measure else RENAMED)
    assert saved["left"]["Title"] == ORIGINAL and saved["right"]["Title"] == "Visible neighbor"
    assert saved["left"]["Draft"] == "Preserved draft left + local" and saved["target"]["Draft"] == "Preserved draft"
    assert saved["right"]["Draft"] == "Neighbor draft" and file.read_bytes() == content
    if not measure and not baseline:
        report["reopen"] = probe(["--reopen"], "reopen.log")
    (folder / "native.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--baseline")
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--paired-baseline", type=Path)
    parser.add_argument("--baseline-has-rename", action="store_true",
                        help="Compare the same rename gesture and cancellation with the previous implementation")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-tab-rename-native")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="tab-rename-", dir=args.output.resolve()))
    print("Evidence:", directory, flush=True)
    executable = args.probe.resolve() if args.probe else build(directory / "build", args.baseline)
    if args.build_only:
        print(executable)
        return
    if args.paired_baseline:
        previous = args.paired_baseline.resolve()
        pairs = []
        for pair in range(args.pairs + 1):
            group = {}
            for name in (("base", "candidate") if pair % 2 == 0 else ("candidate", "base")):
                base = name == "base"
                group[name] = sample(directory / f"{pair}-{name}", previous if base else executable, args.bridge,
                                     baseline=base and not args.baseline_has_rename, measure=True)["padding"]
            pairs.append(group)
        keys = ["returnedMilliseconds", "settledMilliseconds", "netHeapBytes", "workspaceControls", "dialogControls"]
        summary = {
            key: {
                "base": median(pair["base"][key] for pair in pairs[1:]),
                "candidate": median(pair["candidate"][key] for pair in pairs[1:]),
                "pairedDifference": median(pair["candidate"][key] - pair["base"][key] for pair in pairs[1:]),
            } for key in keys
        }
        report = {"warmup": pairs[0], "samples": pairs[1:], "medians": summary}
        (directory / "paired.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps(summary, ensure_ascii=False))
        return
    result = sample(directory / "sample", executable, args.bridge, baseline=bool(args.baseline))
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
