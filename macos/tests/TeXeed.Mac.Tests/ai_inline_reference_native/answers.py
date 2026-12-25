"""Measure answer excerpts in the same reference popup as on KUMA."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zlib
from run import seed


def sample(binary, bridge, narrow, kind, measure=False):
    folder = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home = folder / "project", folder / "home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    text = "合成源文 abc 012"
    if kind in ("multi", "long"):
        text += "\n回合 " + " ".join(f"折行{i:02} Alpha beta 012" for i in range(1,9)) + " 收束 Z.\n末行 End 345"
        if kind == "long":
            text = "\n".join([text]*3)
    else:
        text = "合成答复 abc 012"
    anchor = dict(TurnId="answer", SegmentId="text", Quote=text, Revision="0"*64, Length=len(text), Offset=0)
    if kind.startswith("image"):
        anchor.update(PreviewKind="image")
        if kind == "image":
            anchor.update(PreviewSource="合成插图说明 abc 012")
        elif kind == "imageAround":
            anchor.update(PreviewBefore="前文介绍",PreviewAfter="后文说明")
    if kind in ("formula","wide"):
        anchor.update(PreviewKind="formula",PreviewSource="x^2+1" if kind == "formula" else "x+"*100+"1",PreviewNumber="12")
    entries[0].update(Sources=[], AnswerAnchor=anchor, Title="AI 回答批注")
    entries.insert(1,entries.pop(2))
    for i,e in enumerate(entries):
        e["Number"] = i+1
    file.write_text(json.dumps(book))
    command = [binary, project, "--answer"] + (["--narrow"] if narrow else []) + (["--measure"] if measure else [])
    if kind == "formula":
        command.append("--formula")
    process = subprocess.run(command, env=dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge)),
                             capture_output=True, text=True, timeout=30)
    (folder/"probe.log").write_text(process.stderr)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{folder}\n{process.stderr}")
    result = json.loads(process.stdout)
    if not measure:
        assert result["titles"] == ["#1 · AI 回答批注","#3 · PDF 第 1 页"], result
        expected = {"image":"合成插图说明 abc 012","imageEmpty":"图片（无文字说明）",
                    "imageAround":"前文介绍 … 后文说明","wide":"公式 (12)","formula":"x^2+1"}.get(kind,text)
        assert result["text"] == expected
        width = (322 if narrow else 446) - (14 if kind in ("multi","long") else 0)
        height = 17.29
        if kind == "multi":
            assert result["ends"] == ([13,56,101,147,182,192] if narrow else [13,76,138,182,192]), result
            height *= len(result["ends"])
        elif kind == "long":
            assert len(result["ends"]) == 9 and result["ends"][7] == (249 if narrow else 331)
            height = 140
        elif kind == "formula":
            height = 18.578
            assert all(abs(a-b)<.01 for a,b in zip(result["size"],[49.306,height]))
        assert all(abs(a-b)<.55 for a,b in zip(result["frame"],[17,122.16,width,height])), result
        assert abs(result["state"][1] - 122.16 - height)<.55, result
        data = (project/"answer.pdf").read_bytes()
        assert not re.search(rb"/Subtype\s*/Image\b|AppleColorEmoji",data)
        streams = []
        for body in re.findall(rb"stream\r?\n(.*?)\r?\nendstream",data,re.S):
            try:
                streams.append(zlib.decompress(body))
            except zlib.error:
                continue
        drawings = [b" ".join(stream.split()) for stream in streams if stream.startswith(b"q")]
        assert not any(re.search(rb"(?:^|\s)BI\s",drawing) for drawing in drawings)
        if kind == "formula":
            assert any(b" c " in drawing and b" m " in drawing for drawing in drawings)
        else:
            assert b"MicrosoftYaHeiUI" in data
            if kind in ("short","multi","long","wide"):
                assert b"SegoeUI" in data
            drawing = next(stream for stream in drawings if b" Tm " in stream)
            assert b"13 0 0 13 0 14.027 Tm" in drawing, drawing[:200]
            if kind == "long":
                assert b" 140 re W n" in drawing
        print("PASS", narrow, kind, result["frame"], result["ends"],flush=True)
    return result


def mixed(binary, bridge):
    folder = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home = folder / "project", folder / "home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    entries.insert(1,entries.pop(2))
    entries[2]["Title"] = "PDF 第 3 页 · 区域"
    del entries[3:]
    for i,e in enumerate(entries):
        e["Number"] = i+1
    file.write_text(json.dumps(book))
    process = subprocess.run([binary,project,"--mixed"],
        env=dict(os.environ,TEXEED_HOME=str(home),TEXEED_MAC_BRIDGE=str(bridge)),
        capture_output=True,text=True,timeout=30)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(process.stderr)
    saved = json.loads(file.read_text())["Conversations"][0]
    assert saved["Draft"] == "主草稿不动" and len(saved["Entries"]) == 1
    assert saved["Entries"][0]["Question"] == "PDF 批注"
    return json.loads(process.stdout)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    d, runtime = args.folder.resolve(), args.bridge.resolve()
    result = {"mixed":mixed(d/"probe",runtime)}
    for narrow in [False,True]:
        for kind in ["short","multi","long","image","imageEmpty","imageAround","wide","formula"]:
            result[kind+("380" if narrow else "860")] = sample(d/"probe", runtime, narrow, kind)
    if args.pairs:
        pairs = {"widePairs": [], "pairs": []}
        for i in range(args.pairs + 1):
            versions = {"before": d/"baseline", "candidate": d/"probe"}
            for label in pairs:
                pair = {key: sample(versions[key], runtime, label == "pairs", "long", measure=True)
                        for key in (versions if i % 2 else reversed(versions))}
                if i:
                    pairs[label].append(pair)
        result.update(pairs)
    (d/"answers.json").write_text(json.dumps(result, indent=2, ensure_ascii=False)+"\n")
