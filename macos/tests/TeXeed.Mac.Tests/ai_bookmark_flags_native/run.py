#!/usr/bin/env python3
"""Reuse one saved conversation for the native bookmark flag comparison."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile
from time import sleep

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
QUESTION = "首问标记甲 和 首行标记乙。\n\n第二问行标记。"
ANSWER = ("# 可折叠章节\n\n回答标记甲 和 回答标记乙。\n\n$$a+b$$\n\n"
          "| 项目 | 内容 |\n| --- | --- |\n| 甲 | 表格标记 |\n\n# 末节\n\n末节标记。")
TAIL = "\n\n".join(f"尾段 {index:02}." for index in range(1, 31))
DRAFT = "保留主输入草稿"
BOOKMARKS = [
    ("Zulu", None, "首问标记甲"), ("B 书签", None, "首行标记乙"),
    ("第2问", None, "第二问行标记"), ("Gamma", "answer", "回答标记甲"),
    ("Alpha", "answer", "回答标记乙"), ("公式", "answer", "$$a+b$$"),
    ("表格", "answer", "表格标记"), ("末节", "answer", "末节标记"),
]


def seed(directory, bridge):
    project = directory / "Project"
    project.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nProbe\n\\end{document}\n")
    previous = "1970-01-01T00:00:00Z"
    core = directory / "core"
    projects = core / "ai/projects"
    projects.mkdir(parents=True)

    def turn(identity, question, source):
        return dict(Id=identity, Prompt=question, Question=question, Answer=source, SentAt=previous, CreatedAt=previous,
                    AnsweredAt=previous, EndedAt=previous, Incomplete=False,
                    Segments=[dict(Id=identity + "-answer", Kind="final", Text=source, CreatedAt=previous)])

    conversation = dict(Id="flags", Title="标签复测", Draft=DRAFT,
                        Turns=[turn("flag-turn", QUESTION, ANSWER), turn("tail", "补充", TAIL)])
    record = projects / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    record.write_text(json.dumps(dict(ActiveConversationId="flags", Conversations=[conversation]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))

    def request(command, **fields):
        message = dict(command=command, root=str(project), conversationId="flags", **fields)
        result = subprocess.check_output([bridge], input=json.dumps(message, ensure_ascii=False), text=True, env=env, timeout=20)
        reply = json.loads(result.splitlines()[-1])
        if not reply["ok"]:
            raise RuntimeError(reply["error"])
        return reply["result"]

    original = request("aiNotebook")
    segment = original["conversations"][0]["turns"][0]["segments"][0]
    for name, kind, phrase in BOOKMARKS:
        text = ANSWER if kind else QUESTION
        revision = segment["revision"] if kind else sha256(text.encode()).hexdigest().upper()
        selection = dict(turnId="flag-turn", segmentId=segment["id"] if kind else "@question:0",
                         offset=text.index(phrase), length=len(phrase), quote=phrase, revision=revision)
        latest = request("aiBookmarkAdd", text=name, answerSelection=selection)
    assert [entry["label"] for entry in latest["conversations"][0]["bookmarks"]] == [name for name, _, _ in BOOKMARKS]
    output = directory / "fixture.json"
    output.write_text(json.dumps(latest, ensure_ascii=False))
    formula = next(entry for entry in latest["conversations"][0]["bookmarks"] if entry["label"] == "公式")
    formula["anchor"] = dict(turnId="flag-turn", segmentId=segment["id"], offset=0, length=1,
                             quote=r"$$a+b\tag{1}$$", revision=sha256(ANSWER.encode()).hexdigest().upper())
    legacy = directory / "legacy-formula-fixture.json"
    legacy.write_text(json.dumps(latest, ensure_ascii=False))
    return output, legacy, project, env


def build(sources, directory, baseline):
    inputs = directory / "sources"
    shutil.copytree(sources, inputs)
    delegate = inputs / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    reader = inputs / "AIWorkspaceView.swift"
    accessor = "[]" if baseline else "bookmarkFlagOrigins(leading: readingLanes.textLeading - reading.documentVisibleRect.minX, visible: visibleCharacters(of: transcript))"
    muting = "" if baseline else "bookmarkFlagTargets.removeAll(); bookmarkFlagLocations.removeAll(); updateFoldOverlay()"
    edge = "nil" if baseline else "AIBookmarkFlagGeometry.origin(textLeading: 14, glyphTop: 0, besideOrdinal: true)"
    reader.write_text(reader.read_text() + """
extension AIWorkspaceView {
    var fixtureFlags: [CGPoint] { ACCESSOR }
    func fixtureMuteFlags() { MUTING }
    var fixtureNarrowGutterOrigin: CGPoint? { EDGE }
    var fixtureReader: AIReadingTextView { transcript }
    var fixtureScroll: NSScrollView { reading }
    var fixtureOverlay: NSView { foldOverlay }
    var fixtureFlagColor: NSColor { palette.accent }
    var fixtureTextLeading: CGFloat { readingLanes.textLeading - reading.documentVisibleRect.minX }
    var fixtureFormulaReady: Bool {
        guard let storage = transcript.textStorage else { return false }
        var ready = false
        storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if let formula = value as? AIFormulaGroup, formula.source.contains("a+b") {
                ready = formula.isResolved
                stop.pointee = true
            }
        }
        return ready
    }
    func fixtureToggleHeading(_ title: String) {
        let source = (transcript.string as NSString).range(of: title)
        if source.location != NSNotFound, let box = foldTextRect(source) { clickHeading(NSPoint(x: box.midX, y: box.midY)) }
    }
    func fixtureGlyph(_ phrase: String) -> CGRect? {
        for reader in formulaReaders {
            guard let storage = reader.textStorage else { continue }
            let source = (storage.string as NSString).range(of: phrase)
            if source.location != NSNotFound, let box = placementRectangle(source.location, in: reader) {
                return reader.convert(box, to: foldOverlay)
            }
            if phrase != "a+b" { continue }
            var found: NSRange?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let formula = value as? AIFormulaGroup, formula.source.contains(phrase) {
                    found = range
                    stop.pointee = true
                }
            }
            if let found, let box = placementRectangle(found.location, in: reader) {
                return reader.convert(box, to: foldOverlay)
            }
        }
        return nil
    }
}
""".replace("ACCESSOR", accessor).replace("MUTING", muting).replace("EDGE", edge))
    binary = directory / "probe"
    with (directory / "build.log").open("w") as log:
        subprocess.run(["swiftc", "-O", "-j", "4", "-swift-version", "5", "-parse-as-library",
                        *sorted(inputs.glob("*.swift")), HERE / "Probe.swift", "-o", binary],
                       check=True, timeout=210, stdout=log, stderr=log)
    return binary


def sample(binary, fixture, project, env, output, baseline, functional, mute=False):
    output.mkdir()
    arguments = [binary, fixture, project, output]
    if baseline:
        arguments.append("--baseline")
    if functional:
        arguments.append("--functional")
    if mute:
        arguments.append("--mute")
    result = subprocess.run(arguments, env=env, capture_output=True, text=True, timeout=30)
    (output / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--compare", metavar="REVISION")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--wait-file", type=Path)
    parser.add_argument("--diagnose", action="store_true", help="Pair the candidate with its paint muted")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/ai-bookmark-flags")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="flags-", dir=args.output))
    print(f"Evidence: {directory}", flush=True)
    fixture, legacy, project, env = seed(directory, args.bridge.resolve())
    builds = []
    if args.compare:
        checkout = directory / "checkout"
        checkout.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.compare, str(SOURCE)), cwd=REPO)
        subprocess.run(["tar", "-x", "-C", checkout], input=archive, check=True)
        builds.append(("baseline", build(checkout / SOURCE, directory / "baseline", baseline=True)))
    builds.append(("candidate", build(REPO / SOURCE, directory / "candidate", baseline=False)))

    functional = sample(builds[-1][1], fixture, project, env, directory / "functional", baseline=False, functional=True)
    (directory / "functional.json").write_text(json.dumps(functional, ensure_ascii=False, indent=2) + "\n")
    legacy_sample = sample(builds[-1][1], legacy, project, env, directory / "legacy-formula", baseline=False, functional=True)
    (directory / "legacy-formula.json").write_text(json.dumps(legacy_sample, ensure_ascii=False, indent=2) + "\n")
    if args.compare:
        if args.wait_file:
            print("Ready for paired sampling.", flush=True)
            for _ in range(600):
                if args.wait_file.exists():
                    break
                sleep(.2)
            else:
                raise RuntimeError("Paired sampling gate remained closed")
        pairs = []
        for index in range(args.pairs + 1):
            pair = {}
            for label, binary in builds if index % 2 else reversed(builds):
                pair[label] = sample(binary, fixture, project, env, directory / f"pair-{index}-{label}",
                                     baseline=label == "baseline", functional=False)
            if args.diagnose:
                pair["muted"] = sample(builds[-1][1], fixture, project, env, directory / f"pair-{index}-muted",
                                       baseline=False, functional=False, mute=True)
            if index:
                pairs.append(pair)
        (directory / "performance.json").write_text(json.dumps(dict(baseline=args.compare, warmupPairs=1, pairs=pairs),
                                                               ensure_ascii=False, indent=2) + "\n")
    print("PASS bookmark flags, first question, same-line merge, folded section, table, scroll and width")


if __name__ == "__main__":
    main()
