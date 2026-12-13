#!/usr/bin/env python3
"""Exercise the real AppKit workspace's native tab drag destinations in an isolated project."""
import argparse
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=REPO / "artifacts/macos/TeXeed.app")
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-tab-drag")
    parser.add_argument("--measure-hover", action="store_true")
    parser.add_argument("--overflow", action="store_true")
    parser.add_argument("--tab-swipe", action="store_true")
    parser.add_argument("--previous-tab-swipe", action="store_true")
    parser.add_argument("--legacy-tab-navigation", action="store_true",
                        help="Build the tab-swipe probe against sources without keyboard or three-finger routing")
    parser.add_argument("--allow-old-overflow", action="store_true")
    parser.add_argument("--measure-close-range", action="store_true")
    parser.add_argument("--allow-old-close", action="store_true")
    parser.add_argument("--outer", action="store_true")
    parser.add_argument("--corners", action="store_true")
    parser.add_argument("--local-grid", action="store_true")
    parser.add_argument("--drop-scale", action="store_true")
    parser.add_argument("--before-drop-scale", action="store_true")
    parser.add_argument("--pdf-marking", action="store_true", help="Exercise annotation mode across three real PDF panes")
    parser.add_argument("--allow-old-pdf-marking", action="store_true", help="Measure a baseline that can fail the isolation checks")
    args = parser.parse_args()
    bridge = args.app.resolve() / "Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    isolated_workspace = args.overflow or args.tab_swipe
    if not isolated_workspace and not bridge.is_file():
        parser.error(f"Missing compiled bridge: {bridge}")

    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    source = run / "source"
    source.mkdir()
    for original in sorted(args.sources.glob("*.swift")):
        if original.name == "AppDelegate.swift":
            if isolated_workspace:
                continue
            code = original.read_text()
            start = code.index("@main struct TeXeedMain")
            end = code.index("@MainActor final class AppDelegate")
            code = code[:start] + code[end:]
            if args.pdf_marking or args.drop_scale or args.local_grid or args.corners or args.outer:
                code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
            (source / original.name).write_text(code)
        else:
            shutil.copy2(original, source / original.name)
    binary = run / "TeXeedTabDragProbe"
    selected = "TabSwipeProbe.swift" if args.tab_swipe else "OverflowProbe.swift" if args.overflow else "Probe.swift"
    switches = ["-O", "-j6"] if isolated_workspace else ["-j6"]
    if "var dragModifiers:" in (source / "AdditionalPDFDocks.swift").read_text():
        switches += ["-DLOCAL_SPLITS"]
    if args.tab_swipe and not (args.legacy_tab_navigation or args.previous_tab_swipe):
        switches += ["-DTEXEED_TAB_NAVIGATION"]
    subprocess.run(["swiftc", *switches, "-swift-version", "5", "-parse-as-library", *map(str, source.glob("*.swift")),
                    str(HERE / "DockDrag.swift"), str(HERE / selected), "-o", str(binary)], check=True)
    if isolated_workspace:
        print("Evidence:", run, flush=True)
        flags = (["--allow-old-overflow"] if args.allow_old_overflow else []) + (
            ["--previous"] if args.previous_tab_swipe else [])
        command = [binary, *flags]
        result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        name = "tab-swipe" if args.tab_swipe else "overflow"
        (run / f"{name}.log").write_text(result.stdout + result.stderr)
        print(result.stdout + result.stderr, end="")
        result.check_returncode()
        (run / f"{name}.json").write_text(result.stdout)
        return
    home = run / "home"
    home.mkdir()
    project = run / "DockProject"
    project.mkdir()
    for index, letter in enumerate(("article-alpha", "article-beta", "article-gamma"), 1):
        content = "\\newpage\n".join(f"PDF {letter} page {page}. Some visible printed text.\n"
                                     for page in range(1, index + 1))
        (project / f"{letter}.tex").write_text("\\documentclass{article}\n\\begin{document}\n"
                                             + content + "\\end{document}\n")
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(run / "core"),
               TEXEED_MAC_BRIDGE=str(bridge))
    print("Evidence:", run, flush=True)
    if args.outer:
        for stage in ["--outer", "--outer-reopen"]:
            subprocess.run([binary, "--probe", project, "--drop-scale", stage], env=env, check=True, timeout=90)
        return
    if args.corners:
        subprocess.run([binary, "--probe", project, "--drop-scale", "--corners", *(["--before-drop-scale"] if args.before_drop_scale else [])], env=env, check=True, timeout=90)
        if not args.before_drop_scale:
            subprocess.run([binary, "--probe", project, "--drop-scale", "--corner-reopen"], env=env, check=True, timeout=90)
            single = run / "Single"
            single.mkdir()
            for source_file in project.glob("*.tex"):
                shutil.copy2(source_file, single)
            isolated = dict(env, TEXEED_HOME=str(run / "single-core"))
            subprocess.run([binary, "--probe", single, "--drop-scale", "--corners", "--single"], env=isolated, check=True, timeout=90)
        print((project / "grid.json").read_text())
        return
    if args.local_grid:
        subprocess.run([binary, "--probe", project, "--drop-scale", "--local-grid", *(["--before-drop-scale"] if args.before_drop_scale else [])], env=env, check=True, timeout=90)
        if not args.before_drop_scale:
            subprocess.run([binary, "--probe", project, "--drop-scale", "--local-reopen"], env=env, check=True, timeout=90)
        print((project / "grid.json").read_text())
        return
    if args.drop_scale:
        flags = ["--before-drop-scale"] if args.before_drop_scale else []
        subprocess.run([binary, "--probe", project, "--drop-scale", *flags], env=env, check=True, timeout=90)
        print((project / "scale.json").read_text())
        return
    if args.pdf_marking:
        extra = ["--pdf-marking"] + (["--allow-old-pdf-marking"] if args.allow_old_pdf_marking else [])
        result = subprocess.run([binary, "--probe", project, *extra], env=env, capture_output=True, text=True, timeout=180)
        (run / "pdf-marking.log").write_text(result.stdout + result.stderr)
        print(result.stdout + result.stderr, end="")
        result.check_returncode()
        print((project / "pdf-marking.json").read_text())
        return
    if args.measure_hover:
        subprocess.run([binary, "--probe", project, "--measure-hover"], env=env, check=True, timeout=180)
        print((project / "hover.json").read_text())
        return
    if args.measure_close_range:
        extra = ["--measure-close-range"] + (["--allow-old-close"] if args.allow_old_close else [])
        subprocess.run([binary, "--probe", project, *extra], env=env, check=True, timeout=180)
        print((project / "close-range.json").read_text())
        return
    subprocess.run([binary, "--probe", project], env=env, check=True, timeout=180)
    if not (project / "verified").is_file():
        raise RuntimeError("The native app process ended before verifying the drag workflow")
    keys = json.loads((project / "dock-state.json").read_text())
    notebook = run / "core/ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    with Path(str(notebook) + ".mac-lock").open("ab") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        book = json.loads(notebook.read_text())
        parent = next(row for row in book["Conversations"] if row["Id"] == keys["leftConversation"].split("/")[-1])
        answer = "保留左栏的公式 $x^2$，可以从追问返回。"
        time = "2026-12-05T02:00:00Z"
        parent["Turns"] = [{"Id": "split-answer", "Question": "独立会话来源", "Answer": answer,
                            "CreatedAt": time, "SentAt": time, "AnsweredAt": time,
                            "Segments": [{"Id": "split-answer-body", "Kind": "final", "Text": answer, "CreatedAt": time}]}]
        seeded = notebook.with_suffix(".fixture.tmp")
        seeded.write_text(json.dumps(book, ensure_ascii=False))
        seeded.replace(notebook)
    subprocess.run([binary, "--probe", project, "--reopen"], env=env, check=True, timeout=70)
    if not (project / "reopened").is_file():
        raise RuntimeError("The fresh app process ended before verifying restored tabs")


if __name__ == "__main__":
    main()
