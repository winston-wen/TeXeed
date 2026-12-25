"""KUMA's synthetic branch-source media, expressed only as a project fixture."""
from hashlib import sha256
import json
from pathlib import Path
import struct
import subprocess
import zlib

STAMP = "2026-12-07T05:00:00+08:00"
MIXED = "青岚公式前 $x^2+y^2=1$ 青岚公式后"
FORMULA = "$x^2+y^2=1$"
TABLE_ALT = "表内量块"
PICTURE_ALT = "独立标定图片"
RIGHT_CELL = "玄武最右栏"
TABLE_IMAGE = f"![{TABLE_ALT}](table.png)"
PICTURE = f"![{PICTURE_ALT}](fixture.png)"
TABLE = "\n".join([
    "| 字段与量块 | 内联公式 | 丙侧长字段 | 丁侧长字段 | 戊侧长字段 | 己侧最右 |",
    "| --- | --- | --- | --- | --- | --- |",
    f"| 朱砂普通单元 | {MIXED} | {'m' * 60} | {'n' * 56} | {'w' * 58} | {RIGHT_CELL} {'z' * 42} |",
    f"| {TABLE_IMAGE} | 第二行公式处 | 丙末 | 丁末 | 戊末 | 己末 |",
])
BEFORE = "\n\n".join(f"来源段落 {n}，用于检查回源居中。" for n in range(30))
AFTER = "\n\n".join(f"仍在原会话 {n}，保持原稿。" for n in range(30))
ANSWER = f"{BEFORE}\n\n{TABLE}\n\n{PICTURE}\n\n{AFTER}"
CASES = dict(table=TABLE, mixed=MIXED, formula=FORMULA, tableImage=TABLE_IMAGE, picture=PICTURE)


def png(width, height):
    def chunk(tag, data):
        tagged = tag + data
        return struct.pack(">I", len(data)) + tagged + struct.pack(">I", zlib.crc32(tagged) & 0xffffffff)
    rows = b"".join(b"\0" + bytes((75, 165, 82)) * (width // 2)
                    + bytes((186, 114, 128)) * (width - width // 2) for _ in range(height))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) \
        + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def fixture(root):
    project = root / "project"
    project.mkdir(parents=True)
    (project / "table.png").write_bytes(png(120, 56))
    (project / "fixture.png").write_bytes(png(360, 156))
    home = root / "home"
    storage = home / "ai/projects"
    storage.mkdir(parents=True)
    database = storage / (sha256(str(project.resolve()).upper().encode()).hexdigest().upper() + ".json")
    database.write_text(json.dumps(dict(ActiveConversationId="parent", Conversations=[
        dict(Id="parent", Title="宽表公式与图片出处", Draft="源会话独立草稿",
             SelectedModelId="fixture", SelectedReasoningEffort="", Turns=[
            dict(Id="source-turn", Question="合成的宽表和图片", Answer=ANSWER, CreatedAt=STAMP, SentAt=STAMP,
                 AnsweredAt=STAMP, Segments=[dict(Id="source-body", Kind="final", Text=ANSWER, CreatedAt=STAMP)])]),
        dict(Id="elsewhere", Title="不相关的会话", Draft="保留另一份草稿", Turns=[]),
    ]), ensure_ascii=False))
    return home, project, database


def create_branches(bridge, project, env, include_right_cell=False):
    def call(command, **args):
        request = dict(command=command, root=str(project), conversationId="parent", preserveActiveConversation=True) | args
        response = subprocess.run([bridge], input=json.dumps(request, ensure_ascii=False), text=True, capture_output=True,
                                  check=True, env=env, timeout=15)
        value = json.loads(response.stdout)
        assert value["ok"], value
        return value["result"]

    notebook = call("aiNotebook")
    parent = next(c for c in notebook["conversations"] if c["id"] == "parent")
    source = parent["turns"][0]["segments"][0]
    ids = {}
    cases = CASES | ({"rightColumn": RIGHT_CELL} if include_right_cell else {})
    for name, quote in cases.items():
        index = source["text"].index(quote)
        selection = dict(turnId="source-turn", segmentId=source["id"],
                         offset=index, length=len(quote), quote=quote, revision=source["revision"])
        branch = call("aiBranch", answerSelection=selection)
        child = next(c for c in branch["conversations"] if c["id"] == branch["branchConversationId"])
        anchor = child["branchAnchor"]
        assert child["parentConversationId"] == "parent" and len(child["references"]) == 1
        assert child["references"][0]["protected"] and child["references"][0]["selected"]
        if name == "table":
            assert anchor.get("previewTableMarkdown") == TABLE
            assert anchor["quote"].startswith("字段与量块\r\n内联公式")
            assert f"{MIXED}\r\n" in anchor["quote"] and f"[图片] {TABLE_ALT}\r\n" in anchor["quote"]
            assert child["branchTablePreview"]["presentation"]["tables"]
        elif name == "mixed":
            assert anchor.get("previewTableMarkdown") is None and [part["kind"] for part in anchor["previewParts"]] == ["text", "formula", "text"]
            assert anchor["quote"] == MIXED and anchor["previewParts"][0]["text"] == "青岚公式前 "
            assert anchor["previewParts"][2]["text"] == " 青岚公式后"
        elif name == "formula":
            assert anchor["previewKind"] == "formula" and anchor["previewSource"] == FORMULA[1:-1]
        elif name == "rightColumn":
            assert anchor["quote"] == RIGHT_CELL
        else:
            assert anchor["previewKind"] == "image" and anchor["previewSource"] == (PICTURE_ALT if name == "picture" else TABLE_ALT)
        ids[name] = child["id"]
        if name == "table":
            call("aiDraft", conversationId=child["id"], text="未发送的宽表草稿")
    return ids
