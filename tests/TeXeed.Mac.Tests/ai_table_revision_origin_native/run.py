#!/usr/bin/env python3
"""Replay a saved wide-table branch origin through the actual bridge and native reading view."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
STAMP = "2026-12-06T02:00:00+08:00"
ORIGINAL_RIGHT = "RIGHT-EDGE-0620"
REVISED_RIGHT = "REVISED-WORD-0620"
OLD_LEFT = "行二左"
NEW_LEFT = "左格更新👩🏽‍🔬"
OLD_PARAGRAPH = "表格之后的正文锚点"
NEW_PARAGRAPH = "最新底部段落定位"
FORMULA = "$q_{19}+1$"


def units(text):
    return len(text.encode("utf-16-le")) // 2


def seed(project):
    project.mkdir()
    source = (HERE.parent / "ai_resize_native" / "conversation.md").read_text().strip()
    source = source.replace("| 行二右 |", f"| {FORMULA} |").replace(
        OLD_PARAGRAPH + "。", OLD_PARAGRAPH + "。保留正文选区。")
    anchors = {"right": ORIGINAL_RIGHT, "left-altered": OLD_LEFT, "left": "LEFT-EDGE-0620",
               "header": "右端列", "formula": FORMULA, "body": "保留正文选区", "body-altered": OLD_PARAGRAPH}
    latest_words = dict(anchors, right=REVISED_RIGHT, **{"left-altered": NEW_LEFT, "body-altered": NEW_PARAGRAPH})
    latest = source.replace(ORIGINAL_RIGHT, REVISED_RIGHT).replace(OLD_LEFT, NEW_LEFT).replace(
        OLD_PARAGRAPH, NEW_PARAGRAPH)

    def rows(raw, targets):
        return [
            {"Id": f"row-{index}", "SegmentId": "answer", "Text": block, "Level": 0,
             "Locked": block.startswith("|"), "Before": "\n\n",
             "Links": [{"Id": key, "Label": key, "Offset": units(block[:block.index(word) + len(word)])}
                       for key, word in targets.items() if word in block]}
            for index, block in enumerate(raw.split("\n\n"))
        ]

    # The branch point in the revised last column must be precisely the end of its cell.
    cases = {}
    for key, word in anchors.items():
        anchor = {"TurnId": "root-turn", "SegmentId": "answer", "Offset": units(source[:source.index(word)]),
                  "Length": units(word), "Quote": word, "Revision": "", "CapturedRevisionId": "original"}
        if key == "formula":
            anchor.update(PreviewKind="formula", PreviewSource=word[1:-1])
        cases[key] = anchor
    children = [{"Id": key, "Title": key, "Draft": "", "Permission": 0,
                 "ParentConversationId": "parent", "BranchAnchor": anchor, "Turns": []}
                for key, anchor in cases.items()]
    turn = {"Id": "root-turn", "Question": "请解释长行内公式并附宽表。", "Answer": source,
            "CreatedAt": STAMP, "SentAt": STAMP, "AnsweredAt": STAMP,
            "Segments": [{"Id": "answer", "Kind": "final", "Text": source, "CreatedAt": STAMP}]}
    snapshots = {}
    for name, revision in (("original", False), ("revised", True)):
        item = dict(turn)
        if revision:
            item["RevisionHistory"] = [
                {"Id": "original", "Author": "original", "At": STAMP,
                 "Sources": {"answer": source}, "Rows": rows(source, anchors)},
                {"Id": "changed-cells", "Author": "ai", "At": STAMP,
                 "Sources": {"answer": latest}, "Rows": rows(latest, latest_words)}
            ]
            item["Answer"] = latest
        parent = {"Id": "parent", "Title": "宽表原文", "Draft": "保留草稿", "Permission": 0, "Turns": [item]}
        snapshots[name] = {"ActiveConversationId": "parent", "Conversations": [parent] + children}
    return snapshots, latest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--sources", default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--baseline-sources", type=Path)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/ai-table-revision-origin-native")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(prefix="wide-table-", dir=args.output.resolve()))
    print("Evidence:", evidence, flush=True)
    project = evidence / "Project"
    notebooks, latest = seed(project)
    project_hash = sha256(str(project).upper().encode()).hexdigest().upper()
    versions = [(args.sources, "candidate", False)]
    if args.baseline_sources is not None:
        versions.insert(0, (args.baseline_sources, "baseline", True))
    build = runpy.run_path(str(HERE.parent / "ai_reader_interactions_native" / "run.py"))["build"]
    build.__globals__["HERE"] = HERE
    reports = {}
    bridge = args.bridge.resolve()
    for sources, label, previous in versions:
        location = evidence / label
        location.mkdir()
        # Force the same native formula asset without requiring a local TeX installation.
        # This test asserts the atom's identity, geometry, and clipboard rather than its math artwork.
        core, home = location / "Core", location / "Home"
        home.mkdir()
        math = core / "ai/math-svg"
        math.mkdir(parents=True)
        for formula in ("q_{19}+1", "R_p=\\mathbb{Z}_p[X]/(X^N+1)",
                        "z=A_1+A_2+A_3+A_4+A_5+A_6+A_7+A_8+A_9", "x_i", r"\frac{a+b}{c-d}",
                        r"\left(\frac{x_1+x_2+x_3}{y_1-y_2-y_3}\right)^{m+n}"):
            key = sha256(f"latex-svg-v1\nFalse\n{formula}".encode()).hexdigest().upper()
            shutil.copy2(REPO / "tests/TeXeed.AppTests/Fixtures/eqref/single.svg", math / (key + ".svg"))
        store = core / "ai/projects" / (project_hash + ".json")
        store.parent.mkdir()
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))
        def read(notebook):
            store.write_text(json.dumps(notebook, ensure_ascii=False))
            request = {"command": "aiNotebook", "root": str(project), "conversationId": "parent",
                       "preserveActiveConversation": True}
            outcome = subprocess.run([bridge], input=json.dumps(request), text=True, capture_output=True, check=True,
                                     timeout=20, env=env)
            response = json.loads(outcome.stdout)
            assert response["ok"], response
            return response["result"]

        original = read(notebooks["original"])
        published_revision = original["conversations"][0]["turns"][0]["segments"][0]["revision"]
        for name, notebook in notebooks.items():
            for branch in notebook["Conversations"][1:]:
                branch["BranchAnchor"]["Revision"] = published_revision
            (evidence / (name + ".notebook.json")).write_text(json.dumps(notebook, ensure_ascii=False, indent=2))
            snapshot = read(notebook)
            parent = next(c for c in snapshot["conversations"] if c["id"] == "parent")
            if name == "revised":
                segment = parent["turns"][0]["segments"][0]
                assert segment["text"] == latest and segment["revision"] == "changed-cells"
                assert any(cell["text"] == REVISED_RIGHT and
                           cell["start"] + cell["length"] == segment["linkOffsets"]["right"]
                           for row in segment["presentation"]["tables"][0]["rows"] for cell in row), segment
                assert next(c for c in parent["children"] if c["id"] == "right")["anchor"]["quote"] == ORIGINAL_RIGHT
            (location / (name + ".json")).write_text(json.dumps(snapshot, ensure_ascii=False, indent=2))
        probe = build(sources.resolve(), location)
        command = [probe, project, location]
        if previous:
            command.append("--previous")
        result = subprocess.run(command, env=env, text=True, capture_output=True, timeout=40)
        (location / "native.log").write_text(result.stderr)
        (location / "native.json").write_text(result.stdout)
        if result.returncode:
            print(result.stderr, end="")
            result.check_returncode()
        reports[label] = json.loads(result.stdout)
    if "baseline" in reports:
        for phase in ("original", "revised"):
            before = {row["case"]: row for row in reports["baseline"]["coordinates"][phase]}
            after = {row["case"]: row for row in reports["candidate"]["coordinates"][phase]}
            for case in ("exact-header", "exact-left", "exact-formula", "exact-body", "endpoint-body"):
                if case not in before:
                    continue
                assert before[case]["actualBodySelection"] == after[case]["actualBodySelection"], (phase, case, before[case], after[case])
                if case not in ("exact-body", "endpoint-body"):
                    assert before[case]["actualTableSelection"] == after[case]["actualTableSelection"], (phase, case)
                    assert abs(before[case]["xAfter"] - after[case]["xAfter"]) < 1, (phase, case)
    (evidence / "comparison.json").write_text(json.dumps(reports, ensure_ascii=False, indent=2))
    print(json.dumps(reports, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
