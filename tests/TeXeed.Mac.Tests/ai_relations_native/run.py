#!/usr/bin/env python3
"""Exercise relationship tab restoration in two fresh native AppKit processes."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/ai-relations/native", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--measure", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)

    # Foundation standardizes the macOS temporary directory to /tmp.
    app_path = Path("/tmp") / run.relative_to("/private/tmp") if run.is_relative_to("/private/tmp") else run
    project = app_path / "RelationProject"
    project.mkdir()
    document = project / "Main.tex"
    pages = "\\newpage\n".join(f"PDF preview page {index} of the conversation graph fixture.\n" for index in range(1, 4))
    document.write_text("\\documentclass{article}\n\\begin{document}\n" + pages + "\\end{document}\n")
    core = run / "core"
    store = core / "ai/projects"
    store.mkdir(parents=True)
    book = store / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    quote = "Parent answer source marker 483."
    lead = "".join(f"Reference paragraph {index}. Paragraph text before the selected source.\n\n" for index in range(1, 17))
    tail = "".join(f"Reference paragraph {index}. Paragraph text after the selected source.\n\n" for index in range(17, 33))
    answer = lead + quote + "\n\n" + tail.rstrip()
    time = "2026-12-05T02:00:00Z"
    book.write_text(json.dumps({"ActiveConversationId": "root", "Conversations": [
        {"Id": "root", "Title": "父会话 ROOT", "Permission": 0, "Draft": "父会话草稿 R-17", "Turns": [
            {"Id": "origin", "Question": "来源问题", "Answer": answer, "CreatedAt": time, "SentAt": time,
             "AnsweredAt": time, "Segments": [{"Id": "origin-answer", "Kind": "final", "Text": answer, "CreatedAt": time}]}
        ]},
        {"Id": "child", "Title": "子会话 CHILD", "Permission": 0, "Draft": "子会话草稿 C-29", "Turns": [], "ParentConversationId": "root",
         "BranchAnchor": {"TurnId": "origin", "SegmentId": "origin-answer", "Offset": len(lead),
                          "Length": len(quote), "Quote": quote, "Revision": "original"}},
        {"Id": "other", "Title": "无关会话", "Permission": 0, "Draft": "", "Turns": []},
    ]}, ensure_ascii=False))

    sources = run / "sources"
    shutil.copytree(args.sources, sources)
    delegate = sources / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    probe = run / "TeXeedRelationsProbe.app/Contents/MacOS/TeXeedRelationsProbe"
    probe.parent.mkdir(parents=True)
    (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AIRelationsProbe",
        "CFBundleExecutable": probe.name,
        "CFBundlePackageType": "APPL",
    }))
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                    *map(str, sorted(sources.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)], check=True)
    home = run / "user"
    home.mkdir()
    bridge = args.bridge.resolve()
    environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))
    compilation = subprocess.run([bridge], input=json.dumps({"command": "compile", "mainPath": str(document)}),
                                 env=environment, text=True, capture_output=True, timeout=60, check=True)
    (run / "compile.json").write_text(compilation.stdout)
    output = json.loads(compilation.stdout)
    if not output["ok"] or not output["result"]["success"]:
        raise RuntimeError(compilation.stdout)
    for phase in (("--measure",) if args.measure else ("--seed", "--reopen")):
        subprocess.run([probe, phase, document], env=environment, check=True, timeout=45)


if __name__ == "__main__":
    main()
