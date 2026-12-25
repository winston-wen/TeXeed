#!/usr/bin/env python3
"""Exercise relationship tab restoration in two fresh native AppKit processes."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
REFERENCE = ROOT / "tests/performance-baselines/macos-ai-conversation-graph-20261208/kuma.json"


def verify_geometry(run, geometry, matching_fonts):
    kuma = json.loads(REFERENCE.read_bytes())

    def close(actual, expected, tolerance=0.08):
        assert len(actual) == len(expected) and all(abs(a - b) < tolerance for a, b in zip(actual, expected)), (actual, expected)

    for sample, expected in zip(geometry["samples"], kuma["layouts"], strict=True):
        height_delta = sample["panel"][1] - expected["panel"][1]
        assert sample["panel"][0] == expected["panel"][0]
        close(sample["title"], expected["title"])
        close(sample["help"], expected["help"])
        x, y, width, height = expected["viewport"]
        close(sample["viewport"], [x, y, width, height + height_delta])
        close(sample["canvas"], kuma["canvas"])
        rail = expected["horizontalScroller"]
        if rail is None:
            assert sample["horizontalScroller"] is None
        else:
            x, y, width, height = rail
            close(sample["horizontalScroller"], [x, y + height_delta, width, height])
        for node, reference in zip(sample["nodes"], kuma["nodes"], strict=True):
            assert node["id"] == reference["id"]
            close(node["frame"], reference["frame"])
            width = reference["narrowVisibleWidth"] if rail else reference["frame"][2]
            close([node["visibleWidth"]], [width])

    interaction = kuma["interaction"]
    assert geometry["initialWindowFocus"] and geometry["focusAfterClick"] and geometry["openedWindowFocus"]
    assert geometry["blankHover"] == geometry["hoverCleared"] == {"hand": False, "tip": ""}
    assert geometry["nodeHover"] == {"hand": True, "tip": interaction["tooltipContent"]}
    assert geometry["singleClickOffset"] == 0
    assert [step["x"] for step in geometry["keyboard"]] == interaction["keyboardOffsets"]
    assert geometry["returned"] == {"focusIsGraph": False, "focusIsTab": True, "x": interaction["returnedOffset"]}
    assert geometry["pageOffset"] == interaction["pageOffset"]

    result = {}
    for path in run.glob("graph-*.pdf"):
        data = path.read_bytes()
        assert not re.search(rb"/Subtype\s*/Image\b", data), path
        streams = []
        for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", data, re.S):
            try:
                streams.append(zlib.decompress(stream))
            except zlib.error:
                continue
        content = b"\n".join(block for block in streams if b"BT " in block)
        assert content and not re.search(rb"(?:^|\s)BI\s+", content), path
        inks = {"#" + "".join(f"{round(float(channel)*255):02X}" for channel in match)
                for match in re.findall(rb"([.\d]+)\s+([.\d]+)\s+([.\d]+)\s+(?:sc|SC)\b", content)}
        theme = path.stem.rsplit("-", 1)[-1]
        assert inks.issuperset(kuma["palette"][theme].values()), (path, inks)
        fonts = sorted(name.decode() for name in re.findall(rb"/BaseFont\s+/\w+\+([^\s]+)", data))
        if matching_fonts:
            assert {kuma["headingFont"], kuma["nodeFont"]}.issubset(fonts), (path, fonts)
        report = {"fonts": fonts, "palette": sorted(inks), "imageObjects": 0}
        if path.stem == "graph-620-dark":
            page_height = float(re.search(rb"/MediaBox\s*\[\s*0\s+0\s+[.\d]+\s+([.\d]+)", data)[1])
            origins = []
            pattern = rb"1\s+0\s+0\s+1\s+([-\.\d]+)\s+([-\.\d]+)\s+cm\s+BT\s+\d+\s+0\s+0\s+\d+\s+([-\.\d]+)\s+([-\.\d]+)\s+Tm"
            for ox, oy, tx, ty in re.findall(pattern, content):
                origins.append((round(float(ox) + float(tx), 3), round(page_height - float(oy) - float(ty), 3)))
            expected = [(20, baseline) for baseline in kuma["headingBaseline"]]
            expected += [(node["frame"][0] + 12, node["baseline"]) for node in kuma["nodes"]]
            for x, y in expected:
                assert any(abs(a-x) < 0.005 and abs(b-y) < 0.005 for a, b in origins), (origins, x, y)
            report["textOrigins"] = origins
        result[path.stem] = report
    assert len(result) == 3
    (run / "vector.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/ai-relations/native", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--measure", action="store_true")
    parser.add_argument("--geometry", action="store_true")
    parser.add_argument("--verify-geometry", action="store_true")
    parser.add_argument("--workspace-only", action="store_true", help="Reopen the graph and PDF tabs without entering the adjacent toolbar workflow")
    parser.add_argument("--record-upstream", action="store_true", help="Record source geometry on the baseline without applying the center assertion")
    parser.add_argument("--probe", type=Path)
    args = parser.parse_args()
    args.geometry |= args.verify_geometry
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
    fixture = json.loads((ROOT / "tests/performance-fixtures/ai-upstream-return.json").read_bytes())
    quote = fixture["quote"]
    count = fixture["paragraphsPerSide"]
    lead = "".join(fixture["before"].format(index=index) + "\n\n" for index in range(1, count + 1))
    tail = "\n\n".join(fixture["after"].format(index=index) for index in range(count + 1, count * 2 + 1))
    answer = lead + quote + "\n\n" + tail
    time = "2026-12-05T02:00:00Z"
    conversations = [
        {"Id": "root", "Title": "父会话 ROOT", "Permission": 0, "Draft": fixture["rootDraft"], "Turns": [
            {"Id": "origin", "Question": "来源问题", "Answer": answer, "CreatedAt": time, "SentAt": time,
             "AnsweredAt": time, "Segments": [{"Id": "origin-answer", "Kind": "final", "Text": answer, "CreatedAt": time}]}
        ]},
        {"Id": "child", "Title": "子会话 CHILD", "Permission": 0, "Draft": fixture["childDraft"], "Turns": [], "ParentConversationId": "root",
         "BranchAnchor": {"TurnId": "origin", "SegmentId": "origin-answer", "Offset": len(lead),
                          "Length": len(quote), "Quote": quote, "Revision": "original"}},
        {"Id": "other", "Title": "无关会话", "Permission": 0, "Draft": "", "Turns": []},
    ]
    if args.geometry:
        fixture = json.loads((ROOT / "tests/performance-fixtures/ai-conversation-graph.json").read_bytes())
        existing = {c["Id"]: c for c in conversations}
        conversations = []
        for node in fixture:
            item = existing.get(node["id"], {"Id": node["id"], "Turns": []})
            item.update(Title=node["title"], Draft=node["draft"], ParentConversationId=node.get("parent"))
            conversations.append(item)
        conversations.append(existing["other"])
    book.write_text(json.dumps({"ActiveConversationId": "root", "Conversations": conversations}, ensure_ascii=False))

    probe = args.probe.resolve() if args.probe else None
    if probe is None:
        sources = run / "sources"
        shutil.copytree(args.sources, sources)
        delegate = sources / "AppDelegate.swift"
        delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
        probe = run / "TeXeedRelationsProbe.app/Contents/MacOS/TeXeedRelationsProbe"
        probe.parent.mkdir(parents=True)
        bundled_fonts = probe.parent.parent / "Resources/Assets/Fonts"
        bundled_fonts.mkdir(parents=True)
        shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", bundled_fonts)
        (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "org.texeed.AIRelationsProbe",
            "CFBundleExecutable": probe.name,
            "CFBundlePackageType": "APPL",
        }))
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                        *map(str, sorted(sources.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)], check=True)
    home = run / "user"
    home.mkdir()
    fonts = Path("Library/Application Support/TeXeed/Fonts/WindowsUI")
    installed = Path.home() / fonts / "msyh.ttc"
    if installed.is_file():
        (home / fonts).mkdir(parents=True)
        shutil.copy2(installed, home / fonts / installed.name)
    bridge = args.bridge.resolve()
    environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge),
                       TEXEED_GRAPH_CAPTURE=str(run))
    compilation = subprocess.run([bridge], input=json.dumps({"command": "compile", "mainPath": str(document)}),
                                 env=environment, text=True, capture_output=True, timeout=60, check=True)
    (run / "compile.json").write_text(compilation.stdout)
    output = json.loads(compilation.stdout)
    if not output["ok"] or not output["result"]["success"]:
        raise RuntimeError(compilation.stdout)
    phases = ("--geometry",) if args.geometry else ("--measure",) if args.measure else ("--seed", "--reopen")
    for phase in phases:
        command = [probe, phase, document]
        if args.workspace_only:
            command.append("--workspace-only")
        if args.record_upstream:
            command.append("--record-upstream")
        response = subprocess.run(command, env=environment, check=True, timeout=45, text=True, stdout=subprocess.PIPE)
        (run / (phase[2:] + ".txt")).write_text(response.stdout)
        print(response.stdout, end="")
        if args.verify_geometry:
            verify_geometry(run, json.loads(response.stdout.splitlines()[-1]), installed.is_file())


if __name__ == "__main__":
    main()
