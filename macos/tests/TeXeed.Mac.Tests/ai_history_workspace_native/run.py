#!/usr/bin/env python3
"""Exercise the history tab with 20 isolated sessions and real AppKit focus."""
import argparse
import json
import os
from pathlib import Path
import sys
import re
import runpy
import statistics
import subprocess
import tempfile
import zlib

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
view = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
storage = runpy.run_path(str(HERE.parent / "ai_history_bridge.py"))
ROOT, SOURCE = view["ROOT"], view["SOURCE"]


def build(run, sources, label, probe):
    # Run as a command-line AppKit probe. An inactive .app can consume the first
    # injected mouse press before the search button receives it.
    program = run / label
    files = sorted(path for path in sources.glob("*.swift") if path.name != "AppDelegate.swift")
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-swift-version", "5",
                    "-parse-as-library", *files, probe, "-o", program], check=True, timeout=220)
    return program


def fixture():
    return json.loads((HERE / "fixture.json").read_bytes())


def verify_text(folder, sample, theme, width):
    glyphs = sample["glyphs"]
    assert glyphs["reusedTitles"] == 5
    assert glyphs["wheelOpened"] == ["fixture-3"] and glyphs["wheelFocus"] == "window"
    assert glyphs["buttonFocus"] == glyphs["afterPage"] == "搜索历史对话"
    assert glyphs["afterSearchButton"] == "搜索 AI 历史对话"
    assert glyphs["pageEnter"] == "历史页码"
    assert glyphs["renameTab"] == ["AI 对话标题", "提交标题", "AI 对话标题"]
    # The fixture renames row 7, five 36-DIP rows below KUMA's row 2.
    for name, x, y, height, clip, selection in [
            ("search", 29, 37.547, 16.25, [27, 25, width-92, 16.25], [8, 0]),
            ("page", 48, 696.777, 16.25, [46, 682.71, 28, 19.29], [0, 0]),
            ("renameStart", 57, 288.61, 20, [55, 273.17, width-116, 18], [0, 6]),
            ("rename", 57, 288.61, 20, [55, 273.17, width-116, 18], [6, 0])]:
        observed = glyphs[name]
        assert observed["selection"] == selection and observed["height"] == height, observed
        assert observed["font"] == "Sarasa-Mono-SC-" + ("Light" if theme == "dark" else "Regular")
        assert observed["x"] == x and abs(observed["baseline"] - y) < .26, observed
        assert max(abs(a-b) for a,b in zip(clip, observed["clip"])) < .26, observed
    # Exported text matrices verify the drawing origin independently of control frames.
    for name, marker in {"count": b"0 14.027", "selected": b"0 14.027", "prefix": b"0 14.027",
                         "hint": b"0 11.869", "open": b"0 11.869", "title": b"0 17.264",
                         "idleSearch": b"11 19.547", "idlePage": b"11 21.067",
                         "refresh": b"14 22.027", "next": b"22.027", "accept": b"23.382",
                         "search": b"2 12.547", "rename": b"2 15.44"}.items():
        pdf = (folder / (name + ".pdf")).read_bytes()
        assert not re.search(rb"/Subtype\s*/Image", pdf), name
        drawings = []
        for match in re.finditer(rb"\bstream\r?\n", pdf):
            try:
                draw = b" ".join(zlib.decompress(pdf[match.end():]).split())
            except zlib.error:
                continue
            if b" Tm " in draw:
                assert b" BI " not in draw
                drawings.append(draw)
        assert any(marker + b" Tm " in draw for draw in drawings), name
        glyphs.setdefault("pdfFonts", {})[name] = sorted(set(
            font.decode("ascii") for font in re.findall(rb"/BaseFont\s*/[^+\s]+\+([\w.-]+)", pdf)))


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--bridge", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--probe", type=Path)
    cli.add_argument("--baseline")
    cli.add_argument("--baseline-probe", type=Path)
    cli.add_argument("--raw", action="store_true")
    cli.add_argument("--cycles", type=int, default=0, help="Repeat opening, canceling a rename, filtering and paging")
    args = cli.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="history-workspace-"))
    print("Evidence:", run, flush=True)
    binary = args.probe or build(run, ROOT / SOURCE, "current", HERE / "Probe.swift")

    def trial(program, key, width, theme, capture=False):
        folder = run / key
        home = folder / "home"
        home.mkdir(parents=True)
        faces = Path("Library/Application Support/TeXeed/Fonts/WindowsUI")
        if (Path.home() / faces).is_dir():
            (home / faces).parent.mkdir(parents=True)
            (home / faces).symlink_to(Path.home() / faces, target_is_directory=True)
        project = folder / "project"
        dest = storage["seed"](folder / "core", project, fixture(), "fixture-0")
        original = dest.read_bytes() if args.cycles else None
        call = subprocess.run([program, project, str(width), theme], text=True, capture_output=True, timeout=35 + 4 * args.cycles,
                              env=dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder / "core"),
                                       TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
                                       **({"TEXEED_HISTORY_CYCLES": str(args.cycles)} if args.cycles else {}),
                                       **({"TEXEED_HISTORY_CAPTURE":str(folder)} if capture else {})))
        (folder / "native.log").write_text(call.stderr)
        if call.returncode:
            raise RuntimeError(f"{key} exited {call.returncode}: {call.stderr}")
        sample = json.loads(call.stdout.splitlines()[-1])
        if capture and not args.raw:
            verify_text(folder, sample, theme, width)
        (folder / "native.json").write_text(json.dumps(sample, ensure_ascii=False, indent=2) + "\n")
        if args.cycles:
            assert original == dest.read_bytes(), "Canceled edits changed stored history"
            assert len(sample["samples"]) == args.cycles
            assert all(step["visibleControls"] == 45 for step in sample["samples"])
            return sample
        saved = json.loads(dest.read_text())
        by_id = {c["Id"]:c for c in saved["Conversations"]}
        assert len(by_id) == 19 and "fixture-7" not in by_id
        assert by_id["fixture-6"]["Title"] == "07 renamed fixture" and by_id["fixture-0"]["Title"] == "01 正在打开"
        assert by_id["fixture-4"]["Draft"] == "needle42 draft-only" and saved["FutureNotebook"]["opaque"] == [1,2,3]
        return sample

    if args.cycles:
        sample = trial(binary, "lifecycle", 876, "dark")
        print(sample["samples"][0], sample["samples"][-1])
        return

    report = {"verification": {f"{theme}/{width}": trial(binary, f"{theme}-{width}", width, theme, capture=True)
                             for theme in ("dark", "light") for width in (876,450)}}
    if not args.raw:
        ref = json.loads((ROOT / "tests/performance-baselines/macos-ai-history-workspace-20261207/kuma.json").read_bytes())
        for key, sample in report["verification"].items():
            delta = int(key.split("/")[1])-876
            for name, frame in (ref["frames876"] | {"list":ref["listAt876"]}).items():
                expected = frame.copy()
                if name in ("search","list","hint","rename","title","empty"):
                    expected[2] += delta
                if name in ("搜索历史对话","openBadge","selected","跳转页码","上一页","下一页","submit"):
                    expected[0] += delta
                assert len(sample["frames"][name]) == 4 and all(abs(a-b)<.05 for a,b in zip(expected,sample["frames"][name])), (key,name,expected,sample["frames"][name])
            assert sample["entryFocus"] == "搜索 AI 历史对话"
            assert ["会话列表" if x == "TeXeed.AI.HistoryList" else x for x in sample["tab"]] == ref["tabFromSearch"]
            assert sample["reverse"][:2] == ref["backTabFromPage"]
            assert sample["renameFocus"] == "AI 对话标题" and sample["renameSelectionLength"] == len("07 可改名")
            assert all(sample[name] == "window" for name in ("escapeFocus","commitFocus","deleteFocus"))
            assert sample["otherWindows"] == 0 and sample["selectedOutsideFilter"]
            assert sample["visibleTitles"] == ref["page1Rows"] and sample["opened"] == ["fixture-8"]
    if args.baseline:
        before = args.baseline_probe
        if not before:
            old = run / "historical"
            old.mkdir()
            subprocess.run(["tar","xf","-","-C",old], check=True, input=subprocess.check_output(
                mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT))
            before = build(run, old / SOURCE, "before", HERE / "Probe.swift")
        report["pairs"] = []
        for i in range(8):
            steps = [("before", before), ("candidate", binary)]
            sample = {name: trial(program, f"{name}-{i}", 876, "dark")
                      for name, program in (steps if i%2 == 0 else steps[::-1])}
            if i:
                report["pairs"].append(sample)
            print("pair", i, flush=True)
        report["pairedMedianDelta"] = {key: statistics.median(p["candidate"][key]-p["before"][key] for p in report["pairs"])
                                        for key in ("entryMs", "settledMs", "filterMs", "deleteMs", "netHeapBytes", "visibleControls")}
    (run / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")


if __name__ == "__main__":
    main()
