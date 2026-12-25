#!/usr/bin/env python3
"""Exercise the AppKit window, menu commands and sidebar on a ResearchNote copy."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def catalogue_fixture(run):
    project = run / "Project"
    sections = project / "sections"
    (sections / "empty").mkdir(parents=True)
    internal = sections / "inside"
    internal.mkdir()
    (internal / "inside-only.tex").write_text("Local project file.\n")
    (sections / "local-link").symlink_to("inside", target_is_directory=True)
    outside = run / "outside"
    outside.mkdir()
    (outside / "outside-only.tex").write_text("External file outside the project catalogue.\n")
    (sections / "junction").symlink_to("../../outside", target_is_directory=True)
    (sections / "opened.tex").write_text("Loaded TeX input.\n")
    readonly = sections / "readonly.tex"
    readonly.write_text("Read-only unreferenced TeX input.\n")
    readonly.chmod(0o444)
    main_file = project / "main.tex"
    main_file.write_text("\\documentclass{article}\n\\begin{document}\n\\input{sections/opened}\n\\end{document}\n")
    return main_file


def filename_ordinal_fixture(run, measure):
    project = run / "FilenameOrdinal"
    names = project / "names"
    names.mkdir(parents=True)
    main = project / "main.tex"
    main.write_text("\\documentclass{article}\n\\begin{document}\nFile names.\n\\end{document}\n", encoding="utf-8")
    if measure:
        filenames = [
            f"{index:04d} {'METHOD' if index % 4 == 0 else 'chapter'} {'方法' if index % 2 else 'notes'}.txt"
            for index in range(1799)
        ]
    else:
        filenames = ["Straße essay.txt", "Straẞe review.txt", "Cafe\u0301 draft.txt", "Café final.txt",
                     "ıd lower.txt", "İd dotted.txt", "id plain.txt", "ſcope page.txt",
                     "Kelvin meter.txt", "𐐨 notes.txt", "µ symbol.txt", "\u200bMarker.txt", "\u1c8a tangent.txt"]
    for filename in filenames:
        (names / filename).touch()
    return main


def file_order_fixture(run):
    project = run / "FileOrder"
    project.mkdir()
    main = project / "main.tex"
    main.write_text("\\documentclass{article}\n\\begin{document}\nFile order.\n\\end{document}\n", encoding="utf-8")
    filenames = ["chapter2.tex", "chapter10.tex", "dir2/chapter2.tex", "dir10/chapter10.tex",
                 "Λ-order.tex", "µ-order.tex", "\uE000-plane.tex", "\U00010400-plane.tex"]
    for filename in filenames:
        file = project / filename
        file.parent.mkdir(parents=True, exist_ok=True)
        file.touch()
    return main


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-workspace-menu")
    parser.add_argument("--settings-only", action="store_true")
    parser.add_argument("--rename-only", action="store_true")
    parser.add_argument("--divider-history", action="store_true", help="Check pane widths across project switches and saved history")
    parser.add_argument("--sidebar-split-focus", choices=("before", "check"), help="Check focus when a split sidebar collapses")
    parser.add_argument("--sidebar-focus", choices=("before", "check"), help="Check keyboard focus when the sidebar closes and reopens")
    parser.add_argument("--file-tree-keyboard", choices=("before", "check"), help="Exercise the project file tree with native arrow keys")
    parser.add_argument("--catalogue-only", action="store_true", help="Check the native project tree with empty and linked directories")
    parser.add_argument("--catalogue-before", action="store_true", help="Measure the catalogue before directory rows were supported")
    parser.add_argument("--file-filter", choices=("before", "check"), help="Compare project file filtering on a ResearchNote copy")
    parser.add_argument("--filename-ordinal", choices=("before", "check", "measure"),
                        help="Verify Unicode filename filtering or measure a 1,800-file project")
    parser.add_argument("--file-order", choices=("before", "check"), help="Verify ordering in the native project tree")
    parser.add_argument("--project-name", choices=("before", "check", "measure"), help="Exercise TeX project naming from 排版")
    parser.add_argument("--binary", type=Path, help="Use a compiled native probe")
    parser.add_argument("--compile-only", action="store_true")
    args = parser.parse_args()
    if args.catalogue_before and not args.catalogue_only:
        parser.error("--catalogue-before requires --catalogue-only")
    offscreen = (args.file_filter or args.filename_ordinal or args.file_order or args.sidebar_focus
                 or args.sidebar_split_focus or args.file_tree_keyboard or args.project_name)
    bridge = args.bridge.resolve() if args.bridge else args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    if not bridge.is_file():
        parser.error(f"Missing compiled bridge: {bridge}")

    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    if args.binary:
        binary = args.binary.resolve()
    else:
        source = run / "source"
        source.mkdir()
        for original in sorted(args.sources.glob("*.swift")):
            if original.name == "AppDelegate.swift":
                code = original.read_text()
                start = code.index("@main struct TeXeedMain")
                end = code.index("@MainActor final class AppDelegate")
                code = code[:start] + code[end:]
                if args.catalogue_only or args.divider_history or offscreen:
                    code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
                if offscreen:
                    code = code.replace("        window.makeKeyAndOrderFront(nil)\n", "", 1)
                if args.project_name:
                    code = code.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "", 1)
                    code = code.replace("        configureMenu()\n", "        configureMenu()\n"
                                        "        WorkspaceMenuProbe.seedProjectNamePDF = { $0.seedProjectNamePDF($1) }\n", 1)
                    anchor = '        panel.nameFieldStringValue = name + ".pdf"\n'
                    assert code.count(anchor) == 1
                    code = code.replace(anchor, anchor +
                                        '        if ProcessInfo.processInfo.environment["TEXEED_PROJECT_NAME_PROBE"] != nil {\n'
                                        '            WorkspaceMenuProbe.projectNameExport = panel.nameFieldStringValue\n'
                                        '            return\n'
                                        '        }\n', 1)
                    code += "\nextension AppDelegate { func seedProjectNamePDF(_ path: String) { state.seedProjectNamePDF(path) } }\n"
                (source / original.name).write_text(code)
            elif args.project_name and original.name == "Workspace.swift":
                (source / original.name).write_text(original.read_text() + """
extension Workspace {
    func seedProjectNamePDF(_ path: String) {
        if let mainPath { entries[mainPath]?.pdfPath = path }
    }
}
""")
            else:
                shutil.copy2(original, source / original.name)
        binary = run / "TeXeedWorkspaceProbe"
        probe = run / "Probe.swift"
        shutil.copy2(HERE / "Probe.swift", probe)
        optimization = ["-O"] if args.catalogue_only or offscreen else []
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *optimization, *map(str, source.glob("*.swift")),
                        str(probe), "-o", str(binary)], check=True)
    if args.compile_only:
        print(binary)
        return

    home = run / "home"
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(run / "core"), TEXEED_MAC_BRIDGE=str(bridge))
    if args.rename_only:
        env["TEXEED_WORKSPACE_PROBE_RENAME"] = "1"
    if args.divider_history:
        other = run / "SecondNote"
        shutil.copytree(REPO.parent / "examples/ResearchNote", other, ignore=shutil.ignore_patterns(".texeed"))
        env["TEXEED_WORKSPACE_PROBE_DIVIDER_HISTORY"] = str(other / "main.tex")
    if args.file_order:
        env["TEXEED_WORKSPACE_PROBE"] = str(file_order_fixture(run))
        env["TEXEED_WORKSPACE_PROBE_FILE_ORDER"] = args.file_order
    elif args.filename_ordinal:
        env["TEXEED_WORKSPACE_PROBE"] = str(filename_ordinal_fixture(run, args.filename_ordinal == "measure"))
        env["TEXEED_WORKSPACE_PROBE_FILENAME_ORDINAL"] = args.filename_ordinal
    elif args.catalogue_only:
        env["TEXEED_WORKSPACE_PROBE"] = str(catalogue_fixture(run))
        env["TEXEED_WORKSPACE_PROBE_CATALOGUE"] = "before" if args.catalogue_before else "check"
    elif not args.settings_only:
        project = run / "ResearchNote"
        shutil.copytree(REPO.parent / "examples/ResearchNote", project, ignore=shutil.ignore_patterns(".texeed"))
        env["TEXEED_WORKSPACE_PROBE"] = str(project / "main.tex")
        if args.sidebar_focus:
            env["TEXEED_WORKSPACE_PROBE_SIDEBAR_FOCUS"] = args.sidebar_focus
        if args.sidebar_split_focus:
            env["TEXEED_WORKSPACE_PROBE_SIDEBAR_SPLIT_FOCUS"] = args.sidebar_split_focus
        if args.file_tree_keyboard:
            env["TEXEED_WORKSPACE_PROBE_FILE_TREE_KEYBOARD"] = args.file_tree_keyboard
        if args.project_name:
            env["TEXEED_PROJECT_NAME_PROBE"] = args.project_name
            (project / "alternate.tex").write_text("\\documentclass{article}\n\\title{Alternate entry}\n"
                                                   "\\begin{document}\nSecond entry.\n\\end{document}\n")
            (project.parent / "Standalone.md").write_text("# Standalone Markdown\n")
        if args.file_filter:
            (project / "other.tex").write_text("\\documentclass{article}\n\\begin{document}\nSecond entry.\n\\end{document}\n")
            env["TEXEED_WORKSPACE_PROBE_FILE_FILTER"] = args.file_filter
    result = subprocess.run([binary, "--probe"], env=env, timeout=90, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    (run / "probe.log").write_text(result.stdout)
    print(result.stdout, end="")
    if result.returncode != 0 or "PASS workspace native probe complete" not in result.stdout:
        raise SystemExit(result.returncode or 1)


if __name__ == "__main__":
    main()
