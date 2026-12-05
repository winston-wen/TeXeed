#!/usr/bin/env python3
"""Check the shared WPF Markdown decorations are exported at original UTF-16 offsets."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

SAMPLE = "# 章标题\r\n\r\n🙂 普通 **粗体文字**、*斜体* 和 $x+y$。\r\n\r\n" \
         "> 引用\r\n\r\n- [x] 备忘\r\n\r\n| 项目 | 数量 |\r\n| :--- | ---: |\r\n| 纸笔 | 2 |\r\n"


def utf16(text):
    return len(text.encode("utf-16-le")) // 2


def raw(start, length):
    return SAMPLE.encode("utf-16-le")[start * 2:(start + length) * 2].decode("utf-16-le")


def request(bridge, command, **fields):
    result = json.loads(subprocess.check_output([bridge], input=json.dumps(dict(fields, command=command)).encode()))
    assert result["ok"], result
    return result["result"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    bridge = parser.parse_args().bridge.resolve()
    layout = request(bridge, "markdownLayout", text=SAMPLE)
    blocks = layout["blocks"]
    inlines = layout["inlines"]
    assert [atom["start"] for atom in inlines] == sorted(atom["start"] for atom in inlines)
    assert all(atom["length"] > 0 and 0 <= atom["start"] < atom["start"] + atom["length"] <= utf16(SAMPLE) for atom in inlines + blocks)
    assert any(block["kind"] == "heading" and block["level"] == 1 and raw(block["start"], block["length"]) == "# 章标题" for block in blocks)
    assert any(block["kind"] == "quote" and raw(block["start"], block["length"]) == "> 引用" for block in blocks)
    assert any(block["kind"] == "table" and raw(block["start"], block["length"]).endswith("| 纸笔 | 2 |") for block in blocks)
    bold = next(atom for atom in inlines if atom["kind"] == "bold")
    assert raw(bold["start"], bold["length"]) == "粗体文字"
    assert bold["start"] == utf16(SAMPLE[:SAMPLE.index("粗体文字")])
    italic = next(atom for atom in inlines if atom["kind"] == "italic")
    assert raw(italic["start"], italic["length"]) == "斜体"
    formula = next(atom for atom in inlines if atom["kind"] == "math")
    assert formula["value"] == "x+y" and raw(formula["start"], formula["length"]) == "$x+y$"
    bold_markers = [atom for atom in inlines if atom["kind"] == "hidden" and raw(atom["start"], atom["length"]) == "**"]
    assert len(bold_markers) == 2
    for atom in bold_markers:
        assert raw(atom["revealStart"], atom["revealLength"]) == "**粗体文字**"
    assert any(atom["kind"] == "task" and atom["value"] == "☑" and raw(atom["start"], atom["length"]) == "- [x]" for atom in inlines)
    with tempfile.TemporaryDirectory(prefix="texeed-md-outline-") as temp:
        path = Path(temp) / "原位笔记.md"
        path.write_bytes(SAMPLE.encode("utf-8-sig"))
        opened = request(bridge, "open", mainPath=str(path))
        assert [(entry["title"], entry["line"], entry["level"]) for entry in opened["index"]["outline"]] == [("章标题", 1, 1)]
        next_source = SAMPLE.replace("# 章标题", "## 章标题新稿")
        indexed = request(bridge, "index", mainPath=str(path), contents={str(path): next_source})
        assert [(entry["title"], entry["line"], entry["level"]) for entry in indexed["outline"]] == [("章标题新稿", 1, 2)]
        assert path.read_bytes() == SAMPLE.encode("utf-8-sig")
    print("PASS shared Markdown source and reveal offsets, including CRLF and a surrogate pair")


if __name__ == "__main__":
    main()
