"""Measure file and directory path layout at the same sizes used on KUMA."""
import argparse
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zlib
from run import png, seed

LONG_NAME = "capture_0123456789_ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz_mixed_measurement_very_long_file_name_final_v7.txt"
PREFIX = r"C:\论文附件\Archive_2026\BackgroundAndCrossReferences\DraftsAndReview\Chapter_07\MaterialsBackup\图表数据与补充说明\OK"
LEAF = r"C:\X\开头Alpha_第一组材料_Bravo_第二组数据_🌱中段Checkpoint_第三组图片_Charlie_第四组校注_Delta_第五组测量_Echo_终稿Report🌱_复核End"


def check_path_ink(project):
    for dark, expected in (("true", (255,241,243)), ("false", (31,35,40))):
        for index in range(4):
            file = project / f"ink-{dark}-{index}.pdf"
            colors = []
            for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", file.read_bytes(), re.S):
                try:
                    data = zlib.decompress(stream)
                except zlib.error:
                    continue
                if b" re W n" in data and b"BT" in data:
                    # Only text fills precede BT. Vector emoji retain their own path colors.
                    for rgb in re.findall(rb"([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+sc\s+BT\b", data):
                        colors.append(tuple(round(float(value)*255) for value in rgb))
            assert colors and all(c == expected for c in colors), (file, colors)


def sample(binary, bridge, legacy=False):
    folder = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home = folder / "project", folder / "home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    files = [dict(Name="image-84x52.png", MimeType="image/png", Base64=base64.b64encode(png(84, 52)).decode()),
             dict(Name=LONG_NAME, MimeType="text/plain", Base64="YQ==")]
    for name in (PREFIX, LEAF):
        path = name + "\\"
        files.append(dict(Name=path, MimeType="application/vnd.texeed.directory-reference", Base64="",
                          FolderPath=path, ReferenceKind="directory", ReferencePath=path))
    entries[2:] = [dict(Id="paths", Title="附件：4 项", EntryKind="attachment", Number=3, Files=files)]
    file.write_text(json.dumps(book))
    command = [binary, project, "--paths"] + (["--legacy"] if legacy else [])
    process = subprocess.run(command, env=dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge)),
                             capture_output=True, text=True, timeout=30)
    (folder/"probe.log").write_text(process.stderr)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{folder}\n{process.stderr}")
    result = json.loads(process.stdout)
    if not legacy:
        check_path_ink(project)
        for name, row in result.items():
            wide = name != "narrow"
            expected = ["image-84x52.png", "capture_0123456789_" + ("ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghi…" if wide else "ABCDEFGHIJKLMNOPQR…"),
                        "C:\\论文附件\\Archive_2026\\Background" + ("AndCrossReferences\\Dra…" if wide else "An…") + "\\OK\\",
                        ("C:…\\…ie_第四组校注_Delta_" if wide else "C:\\X\\…") + "第五组测量_Echo_终稿Report🌱_复核End\\"]
            assert row["text"] == expected, row
            assert abs(row["segments"][3][2] - (369.79 if wide else 245.79)) < .01
            assert abs(row["segments"][2][0] - (375.91 if wide else 251.91)) < .01
            assert abs(row["window"][1] - 189.45) < 1
        for i in range(4):
            data = (project/f"path-{i}.pdf").read_bytes()
            assert not re.search(rb"/Subtype\s*/Image\b|AppleColorEmoji", data), (folder, i)
            assert b"SegoeUI" in data
            streams = []
            for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", data, re.S):
                try:
                    streams.append(zlib.decompress(stream))
                except zlib.error:
                    pass
            drawing = next(stream for stream in streams if b" re W n" in stream and b"BT" in stream)
            matrix = re.search(rb"13\s+0\s+0\s+13\s+0\s+([\d.]+)\s+Tm", drawing)
            x, y, w, h = result["initial"]["paths"][i]
            assert matrix and abs(y + h - float(matrix[1]) - [96.96, 124.61, 143.90, 163.19][i]) < .3, drawing[:160]
            assert not re.search(rb"(?:^|\s)BI\s", drawing)
            if i == 3:
                assert b"NotoColorEmoji" in data or b"Twemoji" in data
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("bridge", type=Path)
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
        pairs = []
        for i in range(args.pairs + 1):
            versions = {"before": d/"baseline", "candidate": d/"probe"}
            pair = {key: sample(versions[key], runtime, key == "before")
                    for key in (versions if i % 2 else reversed(versions))}
            if i:
                pairs.append(pair)
        result["pairs"] = pairs
    (d/"paths.json").write_text(json.dumps(result, indent=2, ensure_ascii=False)+"\n")
