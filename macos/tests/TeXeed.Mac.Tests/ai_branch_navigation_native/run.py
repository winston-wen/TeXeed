#!/usr/bin/env python3
"""Compare AppKit branch toolbar docking, downstream and upstream routing, and search focus."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import re
import zlib
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
STAMP = "2026-12-07T05:00:00Z"


def seed(project, core, short_title=False):
    values = []
    names = {"isolated": "孤立根", "root": "关系根", "middle": "中间分支", "leaf": "子" if short_title else "末级分支", "aux": "辅助分支"}
    for key, title in names.items():
        mark = title + "的独立可定位标记。"
        body = "\n\n".join(f"第 {n} 段用于在同一项目里测试定位。"
                           + (mark if n == 12 else "") for n in range(1, 26))
        turns = [dict(Id="turn-"+key, Question="合成的问题", Answer=body, CreatedAt=STAMP, SentAt=STAMP,
                      AnsweredAt=STAMP, Segments=[dict(Id="answer", Kind="final", Text=body, CreatedAt=STAMP)])]
        entry = dict(Id=key, Title=title, Draft="保留"+title, Turns=turns)
        parent = {"middle": "root", "leaf": "middle", "aux": "root"}.get(key)
        if parent:
            quote = names[parent]+"的独立可定位标记。"
            entry.update(ParentConversationId=parent, BranchAnchor=dict(TurnId="turn-"+parent,
                         SegmentId="answer", Quote=quote, Offset=0, Length=len(quote), Revision=""))
        values.append(entry)
    if short_title:
        values.append(dict(Id="empty", Title="无轮次", Draft="保留无轮次", Turns=[]))
    project.mkdir(parents=True)
    location = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper()+".json")
    location.parent.mkdir(parents=True)
    location.write_text(json.dumps(dict(ActiveConversationId="isolated", Conversations=values), ensure_ascii=False))
    return location


def check_toolbar(project):
    for name in ('up', 'down', 'map', 'menu'):
        pdf = (project / (name + '.pdf')).read_bytes()
        assert not re.search(rb'/Subtype\s*/Image\b', pdf), name
        streams = []
        for raw in re.findall(rb'stream\r?\n(.*?)\r?\nendstream', pdf, re.S):
            try:
                streams.append(zlib.decompress(raw))
            except zlib.error:
                continue
        # Quartz uses a bottom-left origin. 25.29 - 7.263 = 18.027 from the top.
        position = rb'28\s+8\.05' if name == 'menu' else rb'9\s+7\.263'
        assert re.search(rb'1\s+0\s+0\s+1\s+' + position + rb'\s+cm\s+BT', b' '.join(streams)), name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--baseline")
    parser.add_argument("--before-executable", type=Path)
    parser.add_argument("--executable", type=Path)
    parser.add_argument("--matching-font-directory", type=Path,
                        default=Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI")
    parser.add_argument("--skip-popup-measurement", action="store_true",
                        help="Dispatch the row command directly in both binaries for an allocation control.")
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--debug", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="branch-nav-"))
    print("Evidence:", out, flush=True)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    ref = ROOT
    if args.baseline:
        ref = out / "snapshot"
        ref.mkdir()
        source = subprocess.check_output(mac_history.archive(args.baseline, SOURCE), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-","-C",ref], input=source, check=True)
    flags = ("-Onone", "-j", "8") if args.debug else ("-O", "-j", "5")
    apps = {"candidate": args.executable.resolve() if args.executable else
            build(ROOT, out/"candidate", "Probe.swift", flags, foreground=False)}
    if args.baseline:
        apps["baseline"] = build(ref, out/"baseline", "Probe.swift",
                                 (*flags, "-DTEXEED_BRANCH_BASELINE"), foreground=False)
    if args.before_executable:
        apps["baseline"] = args.before_executable.resolve()
    pairs = []
    for index in range(args.pairs + 1):
        pair = {}
        for name, binary in list(apps.items())[::(-1 if index % 2 else 1)]:
            home = out / f"{index}-{name}"
            project, core = home / "Project", home / "Core"
            store = seed(project, core, short_title=not args.skip_popup_measurement and name == "candidate")
            fonts = args.matching_font_directory
            has_faces = all((fonts / file).is_file() for file in ("segoeui.ttf", "msyh.ttc"))
            if has_faces:
                private = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
                private.parent.mkdir(parents=True)
                private.symlink_to(fonts.resolve(), target_is_directory=True)
            env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core),
                       TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
            options = ["--record"] if name == "baseline" or args.skip_popup_measurement else []
            if name == "candidate" and has_faces:
                options.append("--expect-windows-ui-faces")
            result = subprocess.run([binary.resolve(), project, *options],
                                    env=env, capture_output=True, text=True, timeout=26)
            (home / "run.log").write_text(result.stderr)
            if result.returncode:
                print(result.stderr, flush=True)
                result.check_returncode()
            if name == "candidate" and not args.skip_popup_measurement:
                check_toolbar(project)
            pair[name] = json.loads(result.stdout)
            assert all(x["Draft"] == "保留"+x["Title"] for x in json.loads(store.read_bytes())["Conversations"])
        if not index:
            (out/"geometry.json").write_text(json.dumps(pair, ensure_ascii=False, indent=2)+"\n")
        else:
            pairs.append({k: v["measurement"] for k,v in pair.items()})
        print("PASS navigation", index, flush=True)
    if pairs:
        (out/"paired.json").write_text(json.dumps(pairs, indent=2)+"\n")


if __name__ == "__main__":
    main()
