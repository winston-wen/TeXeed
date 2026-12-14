"""Exercise the find field and its keyboard loop at the KUMA panel sizes."""
import argparse
import json
import statistics
from pathlib import Path
import re
import subprocess
import tempfile
import zlib
from run import FIXTURE, seed


def sample(binary, bridge, narrow, light, *, baseline=False):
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
    assert x == 31 and abs(y - 54.837) < (0.26 if baseline else 0.005) and result["lineHeight"] == 16.25
    shift = 480 if narrow else 0
    expected = [[20, 35.29, 746.65-shift, 30.25], [772.65-shift, 41.77, 19.08, 17.29],
                [800.73-shift, 35.29, 18.14, 30.25], [824.86-shift, 35.29, 18.14, 30.25]]
    for frame, target in zip(result["frames"][1:5], expected):
        assert max(abs(v-t) for v, t in zip(frame, target)) < (0.4 if baseline else 0.006), frame
    for key in ("downY", "againY", "reopenY", "missY"):
        assert abs(result[key] - 85.54) < (0.5 if baseline else 0.005), (key, result[key])
    i = 12 if narrow else 9
    # The viewport can start in the gap before the first visible paragraph.
    assert result["paragraphBottoms"][i-1] <= 77.54 < result["paragraphBottoms"][i]
    if not baseline:
        assert abs(result["upOffset"] - (1664.30 if narrow else 710.12)) < 0.005
        for key, y in (("openFirst", 85.54), ("closedFirst", 47.29), ("downLine", 85.54), ("againLine", 85.54)):
            assert max(abs(v-t) for v, t in zip(result[key], [56, y, 23.4])) < 0.005, (key, result[key])
        for state in ("open", "closed"):
            for edge in ("Top", "Bottom"):
                assert abs(result[state + edge + "Gap"]) < 0.005
    if not baseline:
        assert result["findShortcut"] == ["query", "1/2", "合成 abc"]
        right = 287.22 if narrow else 767.22
        limit = 601.28 if narrow else 121.28
        # KUMA 0.6.39. A selected range has no visible caret. The insertion
        # coordinate reported by AppKit is the center of the 1-point caret.
        states = [(131, 0, limit, right), (130, 1, limit, None), (130, 0, limit, right - 13),
                  (0, 0, 0, 30.5), (0, 131, limit, None), (131, 0, limit, right),
                  (0, 131, limit, None), (0, 0, 0, 30.5), (0, 131, 0, None),
                  (131, 0, limit, right), (0, 131, 0, None), (6, 0, 0, 82.5), (0, 0, 0, 30.5)]
        for index, (step, expected) in enumerate(zip(result["navigation"], states, strict=True)):
            start, length, offset, caret = expected
            assert step[:2] == [start, length], (index, step)
            assert abs(step[2] - offset) < 0.26, (index, step)
            assert abs(step[5] - 42.29) < 0.005
            assert abs(step[6] - (31 - offset)) < 0.005, (index, step)
            if caret is not None:
                assert abs(step[3] - 0.5 - caret) < 0.005, (index, step)
        reopened = result["reopenedLong"]
        assert reopened[2][2:] == [0, 131] and abs(reopened[2][0] - limit) < 0.26, reopened
        assert abs(result["reopenedLongText"][0] - (31 - limit)) < 0.005
    markers = {"editing": b"2 12.547 Tm", "counter": b"0 14.027 Tm",
               "idle": b"11 19.547 Tm", "next": b"9.493 cm", "previous": b"9.493 cm"}
    if result["frames"][1][3] == 30.25:
        markers.update(editing=b"3 13.547 Tm", next=b"9.743 cm", previous=b"9.743 cm")
        assert result["paste"] == "abc" and result["pasteRange"] == [0, 3]
        for stage, selected in [("typed", [131, 0]), ("end", [131, 0]),
                                ("selectAll", [0, 131]), ("home", [0, 0])]:
            editor, clip, visible = result[stage]
            assert visible[2:] == selected
            assert abs(editor[1] - 41.29) < 0.26
            assert clip[0] == 28 and abs(clip[2] - (262.72 if narrow else 742.72)) < 0.26
            offset = 0 if stage == "home" else (601.28 if narrow else 121.28)
            assert abs(visible[0] - offset) < 0.26 and abs(editor[0] + offset - 28) < 0.26
            x, y = result[stage + "Text"]
            assert abs(x - (31 - offset)) < 0.005 and abs(y - 42.29) < 0.005, (stage, x, y)
            markers[stage] = b" 13.547 Tm"
        markers["blur"] = b"-590.2812 19.547 Tm" if narrow else b"-110.2812 19.547 Tm"
        markers["blurHome"] = b"11 19.547 Tm"
    for name, marker in markers.items():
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
        if name in ("typed", "end", "selectAll", "home"):
            viewport = b"9 7 260.7188 16.25 re W" if narrow else b"9 7 740.7188 16.25 re W"
            assert any(viewport in drawing for drawing in drawings), name
    return result


def compare(candidate, baseline, bridge, count):
    pairs = []
    versions = {"baseline": baseline, "candidate": candidate}
    for index in range(count + 1):
        order = list(versions) if index % 2 == 0 else list(reversed(versions))
        pair = {name: sample(versions[name], bridge, True, False, baseline=name == "baseline")
                for name in order}
        if index:
            pairs.append(pair)
    for metric, filename in (("longMetrics", "long.json"), ("keyMetrics", "keys.json")):
        summarize(candidate.parent / filename, [{k: v[metric] for k,v in p.items()} for p in pairs])


def summarize(path, pairs):
    versions = ("baseline", "candidate")
    medians = {name: [statistics.median(p[name][i] for p in pairs) for i in range(3)] for name in versions}
    medians["pairedDelta"] = [statistics.median(p["candidate"][i] - p["baseline"][i] for p in pairs)
                              for i in range(3)]
    metrics = {"fields": ["milliseconds", "netLiveMallocBytes", "visibleControls"],
               "pairs": pairs, "medians": medians}
    path.write_text(json.dumps(metrics, indent=2) + "\n")
    print(medians)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    if args.pairs < 0 or (args.pairs and not args.baseline):
        parser.error("paired comparison needs --baseline and a positive pair count")
    for binary in (args.candidate, args.baseline):
        if not binary:
            continue
        results = {f"{light}-{narrow}": sample(binary.resolve(), args.bridge.resolve(), narrow, light,
                                              baseline=binary == args.baseline)
                   for light in [False, True] for narrow in [False, True]}
        (binary.parent / "glyphs.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    if args.pairs:
        compare(args.candidate.resolve(), args.baseline.resolve(), args.bridge.resolve(), args.pairs)
