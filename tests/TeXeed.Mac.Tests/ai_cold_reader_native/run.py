#!/usr/bin/env python3
"""Run the AppKit cold reader against the Windows AiColdWheelTests conversation."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T02:00:00Z"
TABLE = "| 项目 | 测量方法 |\n| --- | --- |\n| 长度 | 读刻度 |\n| 用时 | 读秒表 |"
PARAGRAPH = "先读取本组样本中的数据，分别比较测量前后的数值，并保留每次观测的有效位数。"
FORMULA = r"z^x=\operatorname{Rec}(w',c_x)"


def seed(project, core, with_practice, ordinary=False):
    first_blocks = []
    for section in range(1, 16):
        first_blocks.extend((f"## 测量 {section}", PARAGRAPH * 2, f"$$\n{FORMULA}\n$$",
                             TABLE if section % 5 == 0 else PARAGRAPH))
    first = "\n\n".join(first_blocks)
    rows = []
    offset = 0
    for block in first_blocks:
        heading = block.startswith("## ")
        rows.append({"Id": f"answer/{offset}", "SegmentId": "answer", "Level": 2 if heading else 0,
                     "Locked": block.startswith(("$$", "|")), "Text": block[3:] if heading else block,
                     "Before": "\n\n" if offset else "", "Links": [], "OriginalLevel": 2 if heading else 0})
        offset += len(block) + 2

    def turn(number, question, body, activity=0):
        steps = [{"Id": f"step{index}", "Kind": "activity", "Text": f"已记录第 {index} 次读数", "CreatedAt": STAMP}
                 for index in range(1, activity + 1)]
        return {"Id": f"cold-{number}", "Question": question, "Answer": body, "CreatedAt": STAMP,
                "SentAt": STAMP, "AnsweredAt": STAMP, "Collapsed": number in (2, 3, 4, 5, 7),
                "Segments": steps + [{"Id": "answer", "Kind": "final", "Text": body, "CreatedAt": STAMP}]}

    first_turn = turn(1, "读一遍实验记录。", first)
    if not ordinary:
        first_turn["RevisionHistory"] = [{"Id": "revised", "Author": "user", "At": STAMP,
                                          "Rows": rows, "Sources": {"answer": first}}]
    short = f"{PARAGRAPH}\n\n{TABLE}\n\n{PARAGRAPH}\n\n{{{{radio:method:distance:记录距离}}}}\n\n{{{{radio:method:time:记录时间}}}}"
    turns = [first_turn] + [turn(n, f"第 {n} 组怎样读取？", short, n % 4 + 3) for n in range(2, 12)]
    if with_practice:
        for active_turn in turns[1:]:
            active_turn["texeedFormProtocolVersion"] = 1
    conversation = {"Id": "root", "Title": "冷启动阅读夹具", "Draft": "保留冷启动草稿", "Permission": 0,
                    "ReadingTurnId": turns[-1]["Id"], "Turns": turns}
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps({"ActiveConversationId": "root", "Conversations": [conversation]}, ensure_ascii=False))
    math_cache = core / "ai/math-svg"
    math_cache.mkdir()
    cache_key = sha256(f"latex-svg-v1\nTrue\n{FORMULA}".encode()).hexdigest().upper()
    shutil.copy2(ROOT / "tests/TeXeed.AppTests/Fixtures/eqref/single.svg", math_cache / (cache_key + ".svg"))
    return store


def build(sources, run):
    snapshot = run / "sources"
    shutil.copytree(sources, snapshot)
    delegate = snapshot / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    probe = run / "TeXeedColdReaderProbe.app/Contents/MacOS/TeXeedColdReaderProbe"
    probe.parent.mkdir(parents=True)
    fonts = probe.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    (probe.parent.parent / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.AIColdReaderProbe", "CFBundleExecutable": probe.name,
        "CFBundlePackageType": "APPL",
    }))
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                    *map(str, sorted(snapshot.glob("*.swift"))), str(HERE / "Probe.swift"), "-o", str(probe)], check=True)
    return probe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", default=ROOT / "artifacts/cold/native", type=Path)
    parser.add_argument("--sources", default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac", type=Path)
    parser.add_argument("--executable", type=Path, help="Reuse a probe compiled with these fixtures")
    parser.add_argument("--measure", type=int, default=0)
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument("--baseline-sources", type=Path)
    baseline.add_argument("--baseline-executable", type=Path)
    parser.add_argument("--with-practice", action="store_true")
    parser.add_argument("--ordinary-first-turn", action="store_true")
    parser.add_argument("--mode", default="all", choices=("all", "motion", "live", "geometry"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    project, core, home = (run / folder for folder in ("ColdProject", "core", "home"))
    project.mkdir()
    home.mkdir()
    store = seed(project, core, args.with_practice, args.ordinary_first_turn)
    bridge = args.bridge.resolve()
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home))
    if args.with_practice:
        env["TEXEED_TEST_COLD_PRACTICE"] = "1"
    probes = [("candidate", args.executable.resolve() if args.executable else build(args.sources, run / "candidate"))]
    if args.baseline_sources or args.baseline_executable:
        if not args.measure:
            parser.error("the baseline requires --measure")
        old = args.baseline_executable.resolve() if args.baseline_executable else build(args.baseline_sources, run / "baseline")
        probes.insert(0, ("baseline", old))
    measurements = []
    for sample in range(args.measure + 1):
        pair = {}
        for name, probe in probes[::(-1 if sample % 2 else 1)]:
            trace = run / f"{name}-frames-{sample}.json"
            result = subprocess.run([probe, project, store, trace, "measure" if args.measure else args.mode],
                                    env=dict(env, TEXEED_RECORD_COLD_BASELINE="1" if name == "baseline" else "0"),
                                    timeout=45, stdout=subprocess.PIPE, text=True)
            print(name, sample, result.stdout, sep=" ", flush=True)
            result.check_returncode()
            if not args.measure and args.mode == "geometry":
                (run / "geometry.json").write_text(json.dumps(json.loads(result.stdout), indent=2, ensure_ascii=False) + "\n")
            if args.measure:
                pair[name] = json.loads(result.stdout.splitlines()[0])
        if args.measure and sample:
            measurements.append(pair)
    if measurements:
        (run / "measurements.json").write_text(json.dumps(measurements, indent=2, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
