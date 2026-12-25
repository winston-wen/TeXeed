"""Measure the two TextBox layouts in the same reference popup as on KUMA."""
import argparse
from itertools import accumulate
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zlib
from run import seed


def sample(binary, bridge, narrow, multi, measure=False):
    folder = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home = folder / "project", folder / "home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    text = "合成源文 abc 012"
    if multi:
        text += "\n回合 " + " ".join(f"折行{i:02} Alpha beta 012" for i in range(1,9)) + " 收束 Z.\n末行 End 345"
    entries[0]["Question"] = entries[0]["Sources"][0]["Text"] = text
    file.write_text(json.dumps(book))
    command = [binary, project, "--fields"] + (["--narrow"] if narrow else []) + (["--legacy"] if measure else [])
    process = subprocess.run(command, env=dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge)),
                             capture_output=True, text=True, timeout=30)
    (folder/"probe.log").write_text(process.stderr)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{folder}\n{process.stderr}")
    result = json.loads(process.stdout)
    if not measure:
        ends = [13,52,92,132,172,182,192]
        source = ends if narrow else [13,72,132,182,192]
        note = ends if narrow else [13,67,121,179,182,192]
        width = (322 if narrow else 446) - (14 if multi else 0)
        source_height = 14 + (len(source) if multi else 1)*17.29
        state_y = 139.45 + source_height
        assert all(abs(a-b)<.55 for a,b in zip(result["state"],[17,state_y,width,17.29])), result
        for name, offsets, x, y, w, baseline, step in [
            ("source", source, 17, 139.45, width, 21.027, 17.29),
            ("note", note, 16, state_y+18.29, width+2, 19.547, 16.25)
        ]:
            field = result[name]
            assert "".join(field["lines"]) == text
            assert list(accumulate(map(len,field["lines"]))) == (offsets if multi else [len(text)]), field
            assert field["width"] == w and field["x"] == 11, field
            assert all(abs(a-b)<.55 for a,b in zip(field["frame"],[x,y,w,14+step*len(field["lines"])])), field
            assert all(abs(v-baseline-i*step)<.01 for i,v in enumerate(field["y"])), field
        for name, faces in [("source",[b"MicrosoftYaHeiUI",b"SegoeUI"]), ("state",[b"MicrosoftYaHeiUI"]),
                            ("note",[b"Sarasa-Mono-SC-Light"])]:
            data = (project/f"{name}.pdf").read_bytes()
            assert all(face in data for face in faces) and not re.search(rb"/Subtype\s*/Image\b",data), name
            streams = []
            for body in re.findall(rb"stream\r?\n(.*?)\r?\nendstream",data,re.S):
                try:
                    streams.append(zlib.decompress(body))
                except zlib.error:
                    continue
            drawing = next(stream for stream in streams if b" Tm" in stream)
            assert not re.search(rb"(?:^|\s)BI\s",drawing)
            if name == "state":
                matrix = re.search(rb"1 0 0 1 0 ([-\d.]+)\s+cm BT 13 0 0 13 0 ([\d.]+) Tm",drawing)
                assert matrix, drawing[:200]
                result["stateBaseline"] = round(result["state"][1]+result["state"][3]-sum(map(float,matrix.groups())),3)
                assert abs(result["stateBaseline"] - state_y - 14.027) < .55
            else:
                matrix = re.search(rb"13 0 0 -13 11 ([\d.]+) Tm",drawing)
                assert matrix and abs(float(matrix[1])-result[name]["y"][0]) < .01, drawing[:200]
        print("PASS", narrow, multi, result["source"]["frame"], result["note"]["frame"], flush=True)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    d, runtime = args.folder.resolve(), args.bridge.resolve()
    result = {}
    for narrow in [False, True]:
        for multi in [False, True]:
            key = ("multi" if multi else "short") + ("380" if narrow else "860")
            result[key] = sample(d/"probe", runtime, narrow, multi)
    if args.pairs:
        pairs = {"widePairs": [], "pairs": []}
        for i in range(args.pairs + 1):
            versions = {"before": d/"baseline", "candidate": d/"probe"}
            for label in pairs:
                pair = {key: sample(versions[key], runtime, label == "pairs", True, measure=True)
                        for key in (versions if i % 2 else reversed(versions))}
                if i:
                    pairs[label].append(pair)
        result.update(pairs)
    (d/"fields.json").write_text(json.dumps(result, indent=2, ensure_ascii=False)+"\n")
