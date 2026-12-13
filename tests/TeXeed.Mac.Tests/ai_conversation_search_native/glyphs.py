"""Exercise the find field and its keyboard loop at the KUMA panel sizes."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zlib
from run import FIXTURE, seed


def sample(binary, bridge, narrow, light):
    d = Path(tempfile.mkdtemp(dir=binary.parent))
    project, index, env = seed(d, False, False)
    book = json.loads(index.read_text())
    turns = book["Conversations"][0]["Turns"]
    del turns[3:]
    for n, (turn, question, answer) in enumerate(zip(turns,
            ["第一轮问题：合成 abc", "第二轮问题：没有目标词", "第三轮问题：初始折叠"],
            ["第一轮回答也含合成 abc，用于核对按轮计数。", "仅充当不匹配的中间轮。", "第三轮回答含合成 abc，定位后展开。"]), 1):
        if n != 2:
            answer += "".join(f"\n\n第 {n} 轮段落 {i:02}。这是用于区分视口位置的测试正文。Reading anchor {n}/{i:02} for the isolated fixture." for i in range(1, 17))
        turn["Question"] = turn["Prompt"] = question
        turn["Answer"] = turn["Segments"][0]["Text"] = answer
        turn.pop("FoldGroup", None)
        turn["Collapsed"] = n == 3
    index.write_text(json.dumps(book))
    env["TEXEED_MAC_BRIDGE"] = str(bridge)
    args = [binary, project, FIXTURE, "--glyphs"]
    if narrow:
        args.append("--narrow")
    if light:
        args.append("--light")
    process = subprocess.run(args, env=env, capture_output=True, text=True, timeout=30)
    (d / "run.log").write_text(process.stderr)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{d}\n{process.stderr}")
    result = json.loads(process.stdout)
    assert result["order"] == ["query", "query", "query", "previous", "next", "previous", "query", "reader"]
    assert result["initial"] == result["scroll"] == 220
    assert result["afterKeys"] == ["1/2", "合成 abc"]
    assert result["down"] == result["again"] == ["2/2", "next"]
    assert result["up"] == ["1/2", "previous"]
    assert result["miss"] == ["0", "next"]
    assert result["escape"] == ["true", "composer"]
    assert result["draft"] == json.loads(FIXTURE.read_text())["initialDraft"]
    assert result["selection"] == [1, 3] and result["selected"] == 6 and result["reopen"] == "2/2"
    assert result["font"] == "Sarasa-Mono-SC-" + ("Regular" if light else "Light")
    x, y = result["first"]
    assert x == 31 and abs(y - 54.837) < 0.26 and result["lineHeight"] == 16.25
    shift = 480 if narrow else 0
    expected = [[20, 35.29, 746.65-shift, 30.25], [772.65-shift, 41.77, 19.08, 17.29],
                [800.73-shift, 35.29, 18.14, 30.25], [824.86-shift, 35.29, 18.14, 30.25]]
    for frame, target in zip(result["frames"][1:5], expected):
        assert max(abs(v-t) for v, t in zip(frame, target)) < 0.4, frame
    for key in ("downY", "againY", "reopenY", "missY"):
        assert abs(result[key] - 85.54) < 0.5, (key, result[key])
    i = 12 if narrow else 9
    assert result["paragraphs"][i] <= 77.54 < result["paragraphs"][i+1]
    for name, marker in {"editing": b"2 12.547 Tm", "counter": b"0 14.027 Tm",
                         "idle": b"11 19.547 Tm", "next": b"9.493 cm", "previous": b"9.493 cm"}.items():
        data = (project / (name + ".pdf")).read_bytes()
        assert not re.search(rb"/Subtype\s*/Image", data)
        drawings = []
        for stream in re.finditer(rb"\bstream\r?\n", data):
            try:
                drawing = b" ".join(zlib.decompress(data[stream.end():]).split())
            except zlib.error:
                continue
            if b" Tm " in drawing:
                assert b" BI " not in drawing
                drawings.append(drawing)
        assert any(marker in drawing and b"BT " in drawing for drawing in drawings), name
    return result


if __name__ == "__main__":
    binary, bridge = [Path(p).resolve() for p in sys.argv[1:]]
    results = {}
    for light in [False, True]:
        for narrow in [False, True]:
            results[f"{light}-{narrow}"] = sample(binary, bridge, narrow, light)
    (binary.parent / "glyphs.json").write_text(json.dumps(results, ensure_ascii=False, indent=2)+"\n")
