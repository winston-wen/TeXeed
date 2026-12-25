#!/usr/bin/env python3
"""Exercise existing PDF region annotations in a private AppKit workspace."""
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
SOURCE = ROOT / "src/TeXeed.Mac/Sources/TeXeedMac"
ID = "pdf-markers"
DRAFT = "保留主草稿"
NOTES = ("甲区原稿", "乙区原稿")
BOXES = ((75, 90, 100, 50), (220, 165, 80, 42))
PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg=="


def theme_pdf(pages=3):
    """Byte-equivalent to the Windows ThemeTests.WriteThemePdf fixture."""
    kids = " ".join(f"{index + 3} 0 R" for index in range(pages))
    objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Kids [{kids}] /Count {pages} >>",
        *[f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /Font << /F1 {pages + 3} 0 R >> >> /Contents {pages + 4} 0 R >>"] * pages,
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    content = ("BT /F1 22 Tf 50 730 Td (TeXeed - Theme preview) Tj /F1 12 Tf "
               + "0 -24 Td (A native workspace for your next paper.) Tj " * 24 + "ET")
    objects.append(f"<< /Length {len(content)} >>\nstream\n{content}\nendstream")
    text = "%PDF-1.4\n"
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(text))
        text += f"{number} 0 obj\n{obj}\nendobj\n"
    xref = len(text)
    text += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n"
    for offset in offsets:
        text += f"{offset:010} 00000 n \n"
    text += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n"
    return text.encode("ascii")


def build(sources, destination):
    destination.mkdir(parents=True)
    inputs = destination / "sources"
    shutil.copytree(sources, inputs)
    delegate = inputs / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1) + """
extension AppDelegate {
    func openPDFPinFixture(_ first: String) {
        configureWindow()
        connect()
        state.livePreview = false
        state.open(first)
    }

    var pdfPinFixtureState: Workspace { state }
    var pdfPinFixtureAnnotationAnchor: NSView? { ai.pdfPinFixtureAnnotationAnchor }

    func showPDFPinFixture(_ entries: [String], notebook: AINotebook?) {
        crop = false
        for (index, entry) in entries.enumerated() {
            workspace.additionalDocks.add(entry, at: index == 0 ? .right : .bottom)
            let url = URL(fileURLWithPath: entry).deletingPathExtension().appendingPathExtension("pdf")
            state.installPDFPinFixture(url.path, for: entry)
        }
        workspace.additionalDocks.applyAppearance(dark: true, invert: false, autoCrop: false)
        if let notebook { openAIConversation(notebook.activeConversationId, snapshot: notebook) }
        else { update() }
    }

    func closeProbeTarget() { closeWorkspaceTabs([Self.conversationKey("target")]) }
    var probeStatus: String { state.status }
    func openPDFTargetPair(_ id: String) {
        openAIConversation("target")
        openAIConversation(id)
    }
    var selectedPDFConversationKey: String? {
        conversationTabs.first { !$0.value.view.isHiddenOrHasHiddenAncestor && $0.value.view.window != nil }?.key
    }
    func pdfPinFixturePreview(_ entry: String) -> PDFPreview? { workspace.additionalDocks.preview(for: entry) }
}
""")
    workspace = inputs / "Workspace.swift"
    workspace.write_text(workspace.read_text() + """
extension Workspace {
    func installPDFPinFixture(_ url: String, for entry: String) { entries[entry]?.pdfPath = url }
}
""")
    controller = inputs / "AIWorkspaceController.swift"
    controller.write_text(controller.read_text() + """
extension AIWorkspaceController {
    var pdfPinFixtureAnnotationAnchor: NSView? { annotationAnchorView }
}
""")
    preview = inputs / "PDFPreview.swift"
    preview.write_text(preview.read_text() + """
extension PDFPreview {
    var pdfPinFixtureIsMarking: Bool { marking }
    func finishProbeRegion(_ bounds: CGRect) { captureAnnotation(bounds) }
}
""")
    dialogs = inputs / "AIConversationDialogs.swift"
    text = dialogs.read_text()
    position = text.index("override func viewDidAppear()", text.index("final class AIAnnotationEditor"))
    position = text.index("super.viewDidAppear()", position)
    dialogs.write_text(text[:position] + "view.window?.alphaValue = 0\n        " + text[position:])
    binary = destination / "probe"
    with (destination / "build.log").open("w") as log:
        subprocess.run(["swiftc", "-O", "-j", "4", "-swift-version", "5", "-parse-as-library",
                        *sorted(inputs.glob("*.swift")), HERE / "Probe.swift", "-o", binary],
                       check=True, timeout=210, stdout=log, stderr=log)
    return binary


def seed(directory, bridge, *, marking_menu=False, target=False):
    project = directory / "Project"
    project.mkdir(parents=True)
    home = directory / "core"
    project_records = home / "ai/projects"
    project_records.mkdir(parents=True)
    mac_home = directory / "user"
    mac_home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(mac_home), TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    stamp = "1970-01-01T00:00:00Z"
    conversation = dict(Id=ID, Title="PDF 编号复测", Draft=DRAFT, Permission=2,
                        Turns=[dict(Id="turn", Prompt="说明", Question="说明", Answer="保留对话。",
                                    SentAt=stamp, CreatedAt=stamp, AnsweredAt=stamp, EndedAt=stamp)])
    notebook = dict(ActiveConversationId=ID, Conversations=[conversation])
    if target:
        notebook['Conversations'].append(dict(Id="target", Title="乙目标", Draft="乙的草稿", Permission=2, Turns=[], Entries=[]))
    path = project_records / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    path.write_text(json.dumps(notebook, ensure_ascii=False))

    def call(command, **fields):
        request = dict(command=command, root=str(project), conversationId=ID, **fields)
        raw = subprocess.check_output([bridge], input=json.dumps(request, ensure_ascii=False), text=True, env=env, timeout=15)
        reply = json.loads(raw.splitlines()[-1])
        if not reply["ok"]:
            raise RuntimeError(reply["error"])
        return reply["result"]

    originals = (theme_pdf(), theme_pdf(2 if marking_menu else 3) + b"% pane-b\n")
    for name, pdf, note, box in zip(("a", "b"), originals, NOTES, BOXES):
        document = project / f"{name}.pdf"
        document.write_bytes(pdf)
        (project / f"{name}.tex").write_text("\\documentclass{article}\n\\begin{document}\nPDF pin fixture.\n\\end{document}\n")
        x, y, width, height = box
        call("aiAnnotationAdd", text=note, annotation=dict(kind="pdf", pdfPath=document.name,
             pdfRevision=sha256(pdf).hexdigest().upper(), pdfBlocks=[
                 dict(page=1, x=x, y=y, width=width, height=height, imageBase64=PNG)]))
    return project, env


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--source-dir", type=Path, default=SOURCE)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/pdf-annotation-pins-native")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline", action="store_true")
    parser.add_argument("--target", action="store_true")
    parser.add_argument("--close-target", action="store_true")
    parser.add_argument("--context-change", action="store_true")
    parser.add_argument("--cold", action="store_true")
    parser.add_argument("--keyboard", action="store_true")
    parser.add_argument("--marking-menu", action="store_true", help="Track PDF context menus and create annotations in their own panes")
    parser.add_argument("--compare", metavar="REVISION")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--wait-file", type=Path)
    parser.add_argument("--same-pin", action="store_true", help="Compare the same pin gesture in both builds")
    args = parser.parse_args()
    if args.close_target:
        args.target = True
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="pins-"))
    print(f"Evidence: {run}", flush=True)
    if args.compare:
        baseline_binary = args.baseline_binary
        if baseline_binary is None:
            historical = run / "baseline-checkout"
            historical.mkdir()
            relative_source = SOURCE.relative_to(ROOT)
            archive = subprocess.check_output(mac_history.archive(args.compare, str(relative_source)), cwd=ROOT)
            subprocess.run(["tar", "-x", "-C", historical], input=archive, check=True)
            baseline_binary = build(historical / relative_source, run / "baseline")
        baseline = (baseline_binary, args.baseline_bridge or args.bridge, True)
        candidate = (args.binary or build(args.source_dir, run / "candidate"), args.bridge, False)
        if args.wait_file:
            print("Ready for paired sampling.", flush=True)
            from time import sleep
            for _ in range(600):
                if args.wait_file.exists():
                    break
                sleep(0.2)
            else:
                raise RuntimeError("Paired sampling gate remained closed")
        samples = dict(baselineRevision=args.compare, warmupPairs=1, pairs=[])
        for index in range(args.pairs + 1):
            pair = {}
            for config in ((baseline, candidate) if index % 2 else (candidate, baseline)):
                _, _, before = config
                label = "baseline" if before else "candidate"
                pair[label] = exercise(run / f"pair-{index}-{label}", *config[:2], before and not args.same_pin, marking_menu=args.marking_menu,
                                       timing_only=args.marking_menu)
            if index:
                samples["pairs"].append(pair)
        (run / "performance.json").write_text(json.dumps(samples, indent=2, ensure_ascii=False) + "\n")
    else:
        binary = args.binary or build(args.source_dir, run / "build")
        print(json.dumps(exercise(run / "sample", binary, args.bridge, args.baseline,
                                  close_target=args.close_target, target=args.target, context_change=args.context_change, cold=args.cold, keyboard=args.keyboard, marking_menu=args.marking_menu), ensure_ascii=False))


def exercise(directory, binary, bridge, baseline, cold=False, keyboard=False, marking_menu=False, timing_only=False, context_change=False, target=False, close_target=False):
    project, env = seed(directory, bridge.resolve(), marking_menu=marking_menu, target=target)
    flags = ["--baseline"] if baseline else []
    if target:
        flags.append("--target")
    if close_target:
        flags.append("--close-target")
    if context_change:
        flags.append("--context-change")
    if cold:
        flags.append("--cold")
    if keyboard:
        flags.append("--keyboard")
    if marking_menu:
        flags.append("--marking-menu")
    if timing_only:
        flags.append("--timing-only")
    result = subprocess.run([binary, project, *flags], env=env, capture_output=True, text=True, timeout=30)
    (directory / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return json.loads(result.stdout)


if __name__ == "__main__":
    main()
