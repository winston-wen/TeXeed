"""Measure reference title layout at the same sizes used on KUMA."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zlib
from run import seed


def sample(binary, bridge, measure=False, plain=False):
    folder = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home = folder / "project", folder / "home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    entries[1]["Title"] = "第十二章 🌱 Review notes — 混排检验：正文引文、术语与 figure captions，Appendix A.2 补录独立标题及边界确认—最终保存副本"
    if plain:
        entries[1]["Title"] = entries[1]["Title"].replace("🌱", "X")
    file.write_text(json.dumps(book))
    command = [binary, project, "--titles"] + (["--legacy"] if measure else [])
    process = subprocess.run(command, env=dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge)),
                             capture_output=True, text=True, timeout=30)
    (folder/"probe.log").write_text(process.stderr)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{folder}\n{process.stderr}")
    result = json.loads(process.stdout)
    if not measure:
        for name, row in result.items():
            wide = name != "narrow"
            long = "#2 · 第十二章 🌱 Review notes — 混排检验：" + ("正文引文、术语与 fig…" if wide else "…")
            assert row["text"] == ["#1 · main.tex · 源码批注", long], row
            for i, (x, y, width, height) in enumerate(row["titles"]):
                assert abs(x-36) < .3 and abs(y-77.58-i*89.83) < .3
                assert abs(width-(399.11 if wide else 275.11)) < .3 and abs(height-17.29) < .3
                assert abs(row["buttons"][i][0] - (438.11 if wide else 314.11)) < .3

        initial = result["initial"]
        frames = initial["titles"] + initial["buttons"] + initial["captions"]
        for i, (x, y, width, height) in enumerate(frames):
            data = (project/f"title-{i}.pdf").read_bytes()
            assert not re.search(rb"/Subtype\s*/Image\b|AppleColorEmoji|PingFang", data), i
            if i in (0, 1, 2, 3, 5):
                assert b"SegoeUI" in data
            if i not in (2, 3):
                assert b"MicrosoftYaHeiUI" in data
            if i == 1:
                assert b"NotoColorEmoji" in data or b"Twemoji" in data
            for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", data, re.S):
                try:
                    drawing = zlib.decompress(stream)
                except zlib.error:
                    continue
                if b" Tm" in drawing:
                    break
            else:
                raise AssertionError("Missing text matrix")
            assert not re.search(rb"(?:^|\s)BI\s", drawing)
            matrix = re.search(rb"1 0 0 1 0 ([-\d.]+)\s+cm BT\s+(?:[-\d.]+ Tc\s+)?13 0 0 13 ([\d.]+)\s+([\d.]+) Tm", drawing)
            assert matrix, drawing[:200]
            translation, dx, dy = map(float, matrix.groups())
            baseline = y + height - translation - dy
            assert abs(x + dx - [36, 36, 445.11, 445.11, 424, 35.06, 38.06][i]) < .3
            assert abs(baseline - [91.607, 181.437, 91.607, 181.437, 35.027, 65.317, 114.897][i]) < .3
            initial.setdefault("baselines", []).append(round(baseline, 3))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--plain", action="store_true", help="Use X in place of the seedling for paired timing")
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    d, runtime = args.folder.resolve(), args.bridge.resolve()
    # The command-line AppKit probe resolves bundled emoji faces beside the binary.
    assets = runtime.parents[1]/"Assets"
    if not (d/"Assets").exists():
        (d/"Assets").symlink_to(assets, target_is_directory=True)
    result = sample(d/"probe", runtime)
    print(result["initial"], result["narrow"], flush=True)
    if args.pairs:
        if args.plain:
            result = {"substitution": "🌱 → X"}
        pairs = []
        for i in range(args.pairs + 1):
            versions = {"before": d/"baseline", "candidate": d/"probe"}
            pair = {key: sample(versions[key], runtime, measure=True, plain=args.plain)
                    for key in (versions if i % 2 else reversed(versions))}
            if i:
                pairs.append(pair)
        result["pairs"] = pairs
    (d/("plain.json" if args.plain else "titles.json")).write_text(json.dumps(result, indent=2, ensure_ascii=False)+"\n")
