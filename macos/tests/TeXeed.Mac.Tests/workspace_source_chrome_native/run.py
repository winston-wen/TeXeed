#!/usr/bin/env python3
"""Measure source/PDF pane chrome and the actual compiler-output host."""
import argparse
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"


def run():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--project", type=Path, default=ROOT.parent / "examples/ResearchNote")
    p.add_argument("--output", type=Path, default=ROOT / "artifacts/workspace-source-chrome")
    p.add_argument("--baseline", default="5900b9fc")
    p.add_argument("--pairs", type=int, default=7)
    p.add_argument("--before-binary", type=Path)
    p.add_argument("--candidate-binary", type=Path)
    p.add_argument("--reference-pdf", type=Path, help="Provide a compiled ResearchNote PDF instead of running latexmk")
    p.add_argument("--bridge", type=Path, help="Also assert actual source clicks using this TeXeed bridge")
    p.add_argument("--focus-pairs", action="store_true", help="Measure live project keyboard focus in every pair")
    p.add_argument("--cold-ai", action="store_true", help="Restore a project with AI selected before the first source shortcut")
    p.add_argument("--compile-errors", action="store_true", help="Use real XeLaTeX failures and recovery to measure both output badges")
    args = p.parse_args()
    if (args.focus_pairs or args.cold_ai or args.compile_errors) and args.bridge is None:
        p.error("--focus-pairs, --cold-ai and --compile-errors require --bridge")
    xelatex = shutil.which("xelatex") if args.compile_errors else None
    if args.compile_errors and xelatex is None:
        p.error("--compile-errors requires xelatex on PATH")
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", out, flush=True)
    project = out / "ResearchNote"
    if not args.compile_errors:
        shutil.copytree(args.project, project)
        if args.reference_pdf:
            shutil.copy2(args.reference_pdf.resolve(), project / "fixture.pdf")
        else:
            with (out / "latexmk.log").open("w") as log:
                subprocess.run(["latexmk", "-pdf", "-halt-on-error", "-interaction=nonstopmode", "main.tex"],
                               cwd=project, stdout=log, stderr=subprocess.STDOUT, check=True)
            shutil.copy2(project / "main.pdf", project / "fixture.pdf")
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O", "-j", "4", "-module-cache-path", str(out / "swiftcache"))
    binaries = {"baseline": args.before_binary, "candidate": args.candidate_binary}
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        tasks = {}
        if not binaries["baseline"]:
            base = out / "previous"
            base.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.baseline, SOURCE), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", base], input=archive, check=True)
            tasks["baseline"] = pool.submit(build, base, out / "baseline", "Probe.swift", flags, foreground=False)
        if not binaries["candidate"]:
            tasks["candidate"] = pool.submit(build, ROOT, out / "candidate", "Probe.swift", flags, foreground=False)
        for variant, task in tasks.items():
            binaries[variant] = task.result()
    main = project / "main.tex"
    pdf = project / "fixture.pdf"
    fixtures = (HERE / "Probe.swift",) if args.compile_errors else (main, pdf)
    digest = {item.name: hashlib.sha256(item.read_bytes()).hexdigest() for item in fixtures}
    if args.compile_errors:
        for executable in binaries.values():
            resources = executable.resolve().parents[1] / "Resources/Assets"
            fonts = resources / "Fonts"
            fonts.mkdir(parents=True, exist_ok=True)
            for name in ("Noto-COLRv1.ttf", "TeXeedTwemojiVector.ttf"):
                shutil.copy2(ROOT / "prototypes/ai-chat-v02/fonts" / name, fonts)
    private_fonts = Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI"
    status_fonts = [private_fonts / name for name in ("segoeui.ttf", "seguisym.ttf", "msyh.ttc")]
    pairs = []
    for i in range(args.pairs + 1):
        order = ("baseline", "candidate") if i % 2 == 0 else ("candidate", "baseline")
        data = {}
        for name in order:
            home = out / f"{i:02}-{name}-home"
            home.mkdir()
            env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home / "state"))
            if all(path.is_file() for path in status_fonts):
                destination = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
                destination.mkdir(parents=True)
                for path in status_fonts:
                    (destination / path.name).symlink_to(path)
                env["TEXEED_MATCHED_STATUS_FONTS"] = "1"
            flags = ["--baseline"] if name == "baseline" else []
            fixture = project
            if args.compile_errors:
                fixture = home / "CompileOutput"
                fixture.mkdir()
                env["TEXEED_MAC_BRIDGE"] = str(args.bridge.resolve(strict=True))
                env["TEXEED_TEST_XELATEX"] = xelatex
                flags.append("--compile-errors")
            elif args.bridge and (i == 0 or args.focus_pairs or args.cold_ai):
                fixture = home / "ResearchNote"
                shutil.copytree(project, fixture)
                env["TEXEED_MAC_BRIDGE"] = str(args.bridge.resolve(strict=True))
                flags.append("--native-chrome-focus")
                if args.cold_ai:
                    flags.append("--cold-ai")
                    book = home / "state/ai/projects" / (hashlib.sha256(str(fixture).upper().encode()).hexdigest().upper() + ".json")
                    book.parent.mkdir(parents=True)
                    book.write_text(json.dumps({"ActiveConversationId": "cold-focus", "Conversations": [
                        {"Id": "cold-focus", "Title": "冷开焦点", "Draft": "冷开时保留的会话草稿", "Turns": []}]}))
            result = subprocess.run([binaries[name].resolve(), "--probe", fixture, *flags], text=True, env=env,
                                    timeout=40 if args.compile_errors else 15, capture_output=True)
            if result.returncode:
                raise RuntimeError(f"{name}: {result.stderr}")
            data[name] = json.loads(result.stdout)
            assert data[name]["frontUnchanged"]
            if not args.compile_errors:
                assert digest[main.name] == hashlib.sha256((fixture / main.name).read_bytes()).hexdigest()
        if i == 0:
            (out / "functional.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
        else:
            pairs.append(data)
    summary = {
        "baseline": args.baseline, "fixtureSHA256": digest, "warmupPairs": 1,
        "hardware": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "os": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
        "pairs": pairs,
    }
    (out / "appkit.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    run()
