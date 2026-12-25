#!/usr/bin/env python3
"""Exercise native Markdown Return, source mode, and saved byte boundaries."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import shutil
from statistics import median
import subprocess
import tempfile
import uuid

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FIXTURE = "- 父项\r\n  - 子项\r\n\r\n \t  混排  \t后文\r\n\r\n| A | B |\r\n| --- | --- |\r\n| cell-A | cell-B |\r\n\r\n末行\r\n"
WINDOWS_FIXTURES = {
    "A": "- 父项\r\n  - 子项\r\n\r\n末行\r\n",
    "B": "上段\r\n\t  混合缩进\r\n结束准则\r\n",
    "B-LF": "上段\n\t  混合缩进\n结束准则\n",
}
MEASURES = ["millisecondsThroughTextAndLayout", "netLiveMallocBytes", "visibleSourceControls"]


def build(source, folder, jobs):
    copies = folder / "sources"
    shutil.copytree(source, copies)
    currency = copies / "CurrencyInput.swift"
    if currency.exists():
        currency.write_text(currency.read_text().replace("UserDefaults.standard", "currencyProbeDefaults"))
    revision = copies / "AIRevisionPanel.swift"
    revision.write_text(revision.read_text() + "\n@MainActor func currencyRevisionProbe() -> NSTextView { AIRevisionTextView() }\n")
    delegate = copies / "AppDelegate.swift"
    content = delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
    content += '''
@MainActor extension AppDelegate {
    func probeSelectSource(_ path: String) {
        selectSource(path, fromProjectFiles: true)
    }
    func openMarkdownIndentFixture(_ path: String) {
        configureMenu()
        configureWindow()
        connect()
        state.livePreview = false
        state.open(path)
    }
}
'''
    delegate.write_text(content)
    presentation = copies / "MarkdownTextPresentation.swift"
    tip = "(tipBounds, tip?.pieces.count ?? 0)" if "private var tipBounds" in presentation.read_text() else "(.zero, 0)"
    note = 'noteTip?.text.string ?? ""' if "private var noteTip:" in presentation.read_text() else '""'
    movement = 'guard let area = noteTracking, textView.trackingAreas.contains(area), let owner = area.owner as? NSObject, owner.responds(to: NSSelectorFromString("mouseMoved:")) else { return }; _ = owner.perform(NSSelectorFromString("mouseMoved:"), with: event)' if "private var noteTip:" in presentation.read_text() else ''
    preview = "previewFrame()" if "private func previewFrame()" in presentation.read_text() else "nil"
    overflow = "sourcePreview?.object.overflow?.offset ?? objects.values.compactMap { $0.overflow?.offset }.first ?? -1" if "class EquationScroll" in presentation.read_text() else "-1"
    tag = 'inputBlocks.first { $0.kind == .math }?.equationTag ?? ""' if "var equationTag:" in presentation.read_text() else '""'
    presentation.write_text(presentation.read_text() + """
@MainActor extension MarkdownTextPresentation {
    var probeOffset: CGFloat { """ + overflow + """ }
    var probeNote: String { """ + note + """ }
    func probeMove(_ event: NSEvent) { """ + movement + """ }
    var probeTag: String { """ + tag + """ }
    var probeDisplayValue: String { inputBlocks.first { $0.kind == .math }?.value ?? "" }
    var probeInlineMath: [String] { inputInlines.filter { $0.kind == .math }.compactMap { $0.value } }
    var probePreview: NSRect? { """ + preview + """ }
    var probeUnreadable: Int {
        objects.values.filter {
            if case let .imageCaption(text) = $0.content { return text.string.contains("无法读取") }
            return false
        }.count
    }
    var probePictures: [NSRect] {
        objects.keys.sorted().compactMap { start in
            guard let object = objects[start], case .image = object.content else { return nil }
            return objectFrame(from: start, bounds: object.bounds)
        }
    }
    func resolvedDisplay(_ value: String) -> Bool { math.hasResolved(AIMathSpec(source: value, display: true)) }
    var probeTip: (NSRect, Int) { """ + tip + """ }
    var probeMathFrames: [NSRect] {
        objects.keys.sorted().compactMap { start in
            guard let object = objects[start], let value = inputInlines.first(where: {
                $0.kind == .math && NSLocationInRange(start, $0.range)
            })?.value, math.hasResolved(AIMathSpec(source: value, display: false)) else { return nil }
            return objectFrame(from: start, bounds: object.bounds)
        }
    }
}
""")
    table = copies / "MarkdownNativeTable.swift"
    if table.exists():
        table.write_text(table.read_text().replace("copyTable(to: .general)", "copyTable(to: SourceEditor.menuBoard)"))
    editor = copies / "SourceEditor.swift"
    contents = editor.read_text()
    original = "private var sourcePasteboard: NSPasteboard { NSPasteboard.general }"
    if "复制代码块内容" in contents and original not in contents:
        raise RuntimeError("Cannot isolate the code menu clipboard")
    drop = "activeDocument.textView.pictureDrag(Self.menuBoard, point: point, mask: mask, commit: commit) ?? []" if "func pictureDrag(" in contents else "[]"
    contents = contents.replace("private func trackedSourceAnchor(", "fileprivate func trackedSourceAnchor(")
    contents = contents.replace("super.paste(sender)", "_ = super.readSelection(from: sourcePasteboard, type: .string)")
    contents = contents.replace("private func pictureDrag(_ board", "fileprivate func pictureDrag(_ board")
    setting = "super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)"
    contents = contents.replace(setting, setting + "\n        if stillSelecting { SourceEditor.wordSelections?.append(selectedRange()) }")
    editor.write_text(contents.replace(original, "private var sourcePasteboard: NSPasteboard { SourceEditor.menuBoard }") + '''
@MainActor extension SourceEditor {
    static var wordSelections: [NSRange]?
    static let menuBoard = NSPasteboard.withUniqueName()
    func probeDrop(_ point: NSPoint, _ mask: NSDragOperation, _ commit: Bool) -> NSDragOperation {
        ''' + drop + '''
    }
    func probeSelect(_ anchor: Int, _ end: Int) {
        activeDocument.textView.restoreMarkdownSelection(anchor: anchor, end: end)
    }
    var probeAnchor: Int? { activeDocument.textView.trackedSourceAnchor(for: activeDocument.textView.selectedRange()) }
    var probeCodeX: CGFloat { activeDocument.markdownPresentation?.code.frames.first?.offset ?? -1 }
    var probeCodeCount: Int { activeDocument.markdownPresentation?.code.frames.count ?? 0 }
    var probeMarkdownLayoutReady: Bool { activeDocument.markdownPresentation?.verifiedLayout != nil }
    func resolvedDisplay(_ value: String) -> Bool { activeDocument.markdownPresentation?.resolvedDisplay(value) == true }
    var probeOffset: CGFloat { activeDocument.markdownPresentation?.probeOffset ?? -1 }
    var probeNote: String { activeDocument.markdownPresentation?.probeNote ?? "" }
    func probeMove(_ event: NSEvent) { activeDocument.markdownPresentation?.probeMove(event) }
    var probeTag: String { activeDocument.markdownPresentation?.probeTag ?? "" }
    var probeDisplayValue: String { activeDocument.markdownPresentation?.probeDisplayValue ?? "" }
    var probeInlineMath: [String] { activeDocument.markdownPresentation?.probeInlineMath ?? [] }
    var probePreview: NSRect? { activeDocument.markdownPresentation?.probePreview }
    var probeUnreadable: Int { activeDocument.markdownPresentation?.probeUnreadable ?? 0 }
    var probePictures: [NSRect] { activeDocument.markdownPresentation?.probePictures ?? [] }
    var probeTip: (NSRect, Int) { activeDocument.markdownPresentation?.probeTip ?? (.zero, 0) }
    var probeMathFrames: [NSRect] { activeDocument.markdownPresentation?.probeMathFrames ?? [] }
    var probeInlineKinds: [String] { activeDocument.markdownPresentation?.verifiedLayout?.inlines.map { String(describing: $0.kind) } ?? [] }
    var probeAdditionalCarets: Bool { activeDocument.textView.hasAdditionalCarets }
}
''')
    auto = copies / "ReadingAutoScroll.swift"
    if auto.exists():
        code = auto.read_text()
        step = "active?.advance(seconds)" if "func advance(_ seconds:" in code else ""
        auto.write_text(code + """
@MainActor extension ReadingAutoScroll {
    static func probeAdvance(_ seconds: Double) { """ + step + """ }
    static var probeTimer: Bool { active?.timer != nil }
}
""")
    binary = folder / "probe"
    subprocess.run(["swiftc", "-Onone", "-j", str(jobs), "-swift-version", "5", "-parse-as-library",
                    *sorted(copies.glob("*.swift")), HERE / "Probe.swift", "-o", binary], check=True, timeout=150)
    return binary


def replay(binary, bridge, directory, baseline, measure=False, paragraphs=False, indent_only=False, code=False, cells=False, control=None):
    source = directory / "原位.MARKDOWN"
    home = directory / "home"
    home.mkdir(parents=True)
    if control in ("web", "web-code", "web-series"):
        shutil.copyfile(HERE / "web-code.json", directory / "web-code.json")
    if control == "local-links":
        source.write_bytes(("开头\r\n\r\n去 [本篇](#First-Section) [前缀](#first-se) [跨文件](child%20note.md#deep-sub) [越界](../outside.md) [替身](alias.md) [公式](#eq1)\r\n\r\n"
                            "# First Section\r\n\r\n$$\r\nx\\label{eq1}\r\n$$\r\n\r\n# First\r\n\r\n尾部").encode("utf-8-sig"))
        (directory / "child note.md").write_bytes(("开头\n\n[回去](原位.MARKDOWN#First)\n\n" + "段落\n\n" * 40 +
            "Deep **Subheading**\n----------------\n\n末尾").encode("utf-8-sig"))
        (directory / "alias.md").symlink_to("../outside.md")
        (directory.parent / "outside.md").write_text("outside", encoding="utf-8")
    else:
        source.write_bytes(FIXTURE.encode("utf-8-sig"))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(directory / "core"),
               TEXEED_MAC_BRIDGE=str(bridge))
    env["TEXEED_CURRENCY_SUITE"] = "org.texeed.currency." + uuid.uuid4().hex
    flags = ["--measure"] if measure else []
    if cells:
        flags.append("--cells")
        if control:
            flags.append("--" + control)
    if code:
        flags.append("--code")
    if paragraphs:
        flags.append("--paragraphs")
    if indent_only:
        flags.append("--indent-only")
    timeout = 220 if control == "boundary-nested" else 90 if control in ("split", "math", "math-line", "math-words", "word-click", "pictures-blocks", "math-middle", "math-middle-wide", "currency", "currency-off", "pan-table", "pan-selection", "pan-source", "menu-pan", "menu-nested", "display-enter", "display-warm", "display-preview", "equation-tag", "equation-control", "equation-wide", "local-links", "footnote", "embedded-tables", "table-header", "table-size", "inline-edge", "inline-code", "checkbox", "repair-picture", "pictures", "pictures-small", "transfer", "transfer-bitmap") else 25
    if control in ("web", "web-code", "web-series", "guides", "guides-warm", "guides-long", "listed", "listed-long", "continuation", "continuation-text", "picture-upward"):
        timeout = 150
    result = subprocess.run([binary, source, "--before" if baseline else "--candidate", *flags], capture_output=True,
                            text=True, env=env, timeout=timeout)
    (directory / "probe.log").write_text(result.stdout + result.stderr, encoding="utf-8")
    if result.returncode:
        raise RuntimeError(result.stderr or result.stdout)
    return json.loads(result.stdout)


def compare_windows_fixtures(binary, bridge, directory, before=False):
    home = directory / "home"
    home.mkdir(parents=True)
    for name, raw in WINDOWS_FIXTURES.items():
        (directory / (name + ".md")).write_bytes(raw.encode("utf-8-sig"))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(directory / "core"),
               TEXEED_MAC_BRIDGE=str(bridge))
    flags = ["--redo-before"] if before else []
    result = subprocess.run([binary, directory, "--windows-fixtures", *flags], capture_output=True,
                            text=True, env=env, timeout=25)
    (directory / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stderr or result.stdout)
    output = json.loads(result.stdout)
    for name, raw in WINDOWS_FIXTURES.items():
        output[name]["sourceSHA256"] = sha256(raw.encode("utf-8-sig")).hexdigest()
        output[name]["savedSHA256"] = sha256((directory / (name + ".md")).read_bytes()).hexdigest()
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/markdown-newline-native")
    parser.add_argument("--compare")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--candidate-probe", type=Path)
    parser.add_argument("--before-probe", type=Path)
    parser.add_argument("--before-bridge", type=Path)
    parser.add_argument("--windows-fixtures-only", action="store_true")
    parser.add_argument("--control", choices=["literal", "repeat", "tools", "tools-warm", "structure", "range", "boundary", "boundary-nested", "boundary-warm", "pairs", "pairs-warm", "colors", "colors-warm", "menu", "menu-indent", "emphasis", "emphasis-grid", "emphasis-warm", "emphasis-grid-warm", "split", "math", "math-line", "math-words", "word-click", "pictures-blocks", "math-middle", "math-middle-wide", "currency", "currency-off", "pan-table", "pan-selection", "pan-source", "menu-pan", "menu-nested", "display-enter", "display-warm", "display-preview", "equation-tag", "equation-control", "equation-wide", "local-links", "footnote", "embedded-tables", "table-header", "table-size", "inline-edge", "inline-code", "checkbox", "repair-picture", "pictures", "pictures-small", "transfer", "transfer-bitmap", "web", "web-code", "web-series", "guides", "guides-warm", "guides-long", "listed", "listed-long", "continuation", "continuation-text", "picture-upward"])
    parser.add_argument("--cells", action="store_true")
    parser.add_argument("--code", action="store_true")
    parser.add_argument("--paragraphs", action="store_true")
    parser.add_argument("--before-indent-only", action="store_true", help="Compare with the pre-401 Return behavior")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="newline-indent-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)

    old = args.before_probe
    new = args.candidate_probe
    if args.compare and old is None:
        base = run / "baseline"
        base.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.compare, str(SWIFT)), cwd=ROOT)
        subprocess.run(["tar", "-x", "-C", base], input=archive, check=True)
        if new is None:
            with ThreadPoolExecutor(max_workers=2) as pool:
                before = pool.submit(build, base / SWIFT, run / "build-before", 3)
                candidate = pool.submit(build, ROOT / SWIFT, run / "build-candidate", 3)
                old, new = before.result(), candidate.result()
        else:
            old = build(base / SWIFT, run / "build-before", 6)
    if new is None:
        new = build(ROOT / SWIFT, run / "build-candidate", 6)

    bridge = args.bridge.resolve()
    if args.windows_fixtures_only:
        if old:
            result = {"beforeRevision": args.compare, "warmupPairs": 1, "before": [], "candidate": []}
            variants = [("before", old.resolve()), ("candidate", new.resolve())]
            for index in range(args.samples + 1):
                for label, binary in variants if index % 2 == 0 else reversed(variants):
                    data = compare_windows_fixtures(binary, bridge, run / f"{label}-{index}", before=label == "before")
                    if index:
                        result[label].append(data["B"]["redo"])
        else:
            result = compare_windows_fixtures(new.resolve(), bridge, run / "windows-fixtures")
        (run / "windows-fixtures.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        print("PASS both byte-exact Windows fixtures and LF redo in AppKit")
        return
    runs = [("candidate", new.resolve())]
    if old:
        runs.insert(0, ("before", old.resolve()))
    data = dict(beforeRevision=args.compare, sourceSHA256=sha256(FIXTURE.encode("utf-8-sig")).hexdigest(),
                warmupPairs=int(bool(old)), before=[], candidate=[])
    for index in range(args.samples + data["warmupPairs"]):
        for label, binary in runs if index % 2 == 0 else list(reversed(runs)):
            runtime = args.before_bridge.resolve() if label == "before" and args.before_bridge else bridge
            row = replay(binary, runtime, run / f"{label}-{index}", baseline=label == "before", measure=bool(old),
                         paragraphs=args.paragraphs, code=args.code, cells=args.cells, control=args.control, indent_only=label == "before" and args.before_indent_only)
            if index >= data["warmupPairs"]:
                data[label].append(row)
    if args.code or args.cells:
        data.pop("sourceSHA256")
        if old:
            data["measures"] = {}
            metrics = ["milliseconds", "netLiveMallocBytes", "controls", "typeMS", "typeBytes"]
            if args.control in ("currency", "currency-off"):
                metrics.append("immediateMS")
            if args.control in ("pan-table", "pan-selection", "pan-source"):
                metrics.extend(["immediateMS", "distance"])
            if args.control in ("math-middle", "math-middle-wide"):
                metrics.extend(["armMS", "armBytes", "activeViews", "distance"])
            if args.control == "local-links":
                metrics.extend(["repeatMS", "repeatBytes", "targetControls"])
            if args.control in ("continuation", "continuation-text"):
                metrics.extend(["immediateMS", "clip"])
            if args.control in ("guides", "guides-warm", "guides-long", "listed", "listed-long", "display-preview"):
                metrics.append("immediateMS")
            if args.control in ("web", "web-code"):
                metrics.extend(["immediateMS", "objects", "repeatSyncMS", "repeatMS", "repeatBytes"])
            if args.control in ("transfer", "transfer-bitmap", "repair-picture"):
                metrics.extend(["immediateMS", "images"])
            if args.control in ("pictures", "pictures-small"):
                metrics.extend(["resizeMS", "immediateMS", "switchSyncMS", "switchMS", "switchBytes", "firstFrame"])
            if args.control:
                data["control"] = args.control
                if args.control not in ("tools", "tools-warm", "structure", "range", "boundary", "boundary-nested", "boundary-warm", "pairs", "pairs-warm", "colors", "colors-warm", "menu", "menu-indent", "emphasis", "emphasis-grid", "emphasis-warm", "emphasis-grid-warm", "split", "math", "math-line", "math-words", "word-click", "pictures-blocks", "math-middle", "math-middle-wide", "currency", "currency-off", "pan-table", "pan-selection", "pan-source", "menu-pan", "menu-nested", "display-enter", "display-warm", "display-preview", "equation-tag", "equation-control", "equation-wide", "local-links", "footnote", "embedded-tables", "table-header", "table-size", "inline-edge", "inline-code", "checkbox", "repair-picture", "pictures", "pictures-small", "transfer", "transfer-bitmap", "web", "web-code", "web-series", "guides", "guides-warm", "guides-long", "listed", "listed-long", "continuation", "continuation-text", "picture-upward"):
                    metrics.extend(["repeatMS", "repeatBytes"])
            for key in metrics:
                a, b = ([row[key] for row in data[label]] for label in ("before", "candidate"))
                data["measures"][key] = dict(beforeMedian=median(a), candidateMedian=median(b),
                    pairedDeltaMedian=median(y - x for x, y in zip(a, b, strict=True)))
        (run / ("cells.json" if args.cells else "code.json")).write_text(json.dumps(data, indent=2) + "\n")
        if args.control:
            print("PASS Markdown", args.control)
            return
        print("PASS table breaks, paste, preview and undo" if args.cells else "PASS code layout, drag, caret, edit, undo and mode switch")
        return
    if args.paragraphs:
        data.pop("sourceSHA256")
        if old:
            data["measures"] = {}
            for key in ("milliseconds", "netLiveMallocBytes", "controls"):
                def total(entry):
                    return sum(row[key] for row in entry["paragraphs"])
                a, b = ([total(row) for row in data[label]] for label in ("before", "candidate"))
                data["measures"][key] = dict(beforeMedian=median(a), candidateMedian=median(b),
                    pairedDeltaMedian=median(y - x for x, y in zip(a, b, strict=True)))
        (run / "paragraphs.json").write_text(json.dumps(data, indent=2) + "\n")
        print("PASS AppKit paragraph mapping, line heights, navigation, joins and code edges")
        return
    if old:
        assert all(a["otherEditors"] == b["otherEditors"] for a, b in zip(data["before"], data["candidate"], strict=True))
        data["measures"] = {}
        for key in MEASURES:
            a = [entry[key] for entry in data["before"]]
            b = [entry[key] for entry in data["candidate"]]
            data["measures"][key] = dict(beforeMedian=median(a), candidateMedian=median(b),
                                         pairedDeltaMedian=median(y - x for x, y in zip(a, b)))
    (run / "native.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("PASS native Markdown Return, source toggling, undo and redo, cell exit and exact staged save bytes")


if __name__ == "__main__":
    main()
