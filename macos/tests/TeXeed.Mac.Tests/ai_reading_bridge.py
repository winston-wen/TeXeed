"""Verify formula/table anchors and revision persistence through the macOS bridge."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
import json
import os
import subprocess
import tempfile

fixture = (
    "看 $x^2$ 和下面的推导。\n\n"
    r"\[\frac{a}{b}=c\tag{1}\label{eq:ratio}\]" "\n\n"
    "| 项目 | 值 |\n| --- | --- |\n| 比例 | $a/b$ |\n\n"
    r"见 \eqref{eq:ratio}。"
)
cross = r"跨轮看 \eqref{1:eq:ratio}。"
stamp = "2026-12-05T02:00:00Z"
parser = argparse.ArgumentParser(description=__doc__)
repository = Path(__file__).resolve().parents[2]
parser.add_argument("bridge", nargs="?", type=Path, default=repository /
                    "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge")
executable = parser.parse_args().bridge.resolve()
bridge = [str(executable)]
if executable.suffix == ".dll":
    bridge.insert(0, os.environ.get("DOTNET", "dotnet"))


def turn(identity, source):
    return dict(Id=identity, Question="排版样例", Answer=source, CreatedAt=stamp, SentAt=stamp, AnsweredAt=stamp,
                Segments=[dict(Id=identity+"-answer", Kind="final", Text=source, CreatedAt=stamp)])

def utf16(source, start, length):
    return source.encode("utf-16-le")[2*start:2*(start+length)].decode("utf-16-le")

def first(book):
    return next(items for items in book["conversations"] if items["id"] == "fixture-root")

def select(segment, offset, length):
    return dict(turnId="fixture-turn", segmentId=segment["id"], revision=segment["revision"], offset=offset,
                length=length, quote=utf16(segment["text"], offset, length))

def modification(row, source):
    parts = [{"kind": "text", "value": source}]
    parts.extend({"kind": "keep", "value": part["value"]} for part in row["parts"] if part["kind"] == "keep")
    return dict(row=row["id"], position="replace", paragraphs=[dict(level=row["level"], parts=parts)])

class Responses(BaseHTTPRequestHandler):
    received = []
    def log_message(self, *_):
        pass
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.received.append(request)
        body = json.loads(request["input"][0]["content"])
        display = next(row for row in body["rows"] if row["text"].startswith(r"\["))
        table = next(row for row in body["rows"] if row["text"].startswith("|"))
        changes = [
            modification(display, r"\[\frac{a}{b}=c+1\tag{1}\label{eq:ratio}\]"),
            modification(table, "| 项目 | 值 |\n| --- | --- |\n| 更新比例 | $a/b$ |"),
        ]
        answer = dict(target=body["target"], version=body["version"], changes=changes)
        envelope = dict(type="message", role="assistant", content=[dict(type="output_text", text=json.dumps(answer, ensure_ascii=False))])
        data = ("data: " + json.dumps(dict(type="response.completed", response=dict(output=[envelope])), ensure_ascii=False) + "\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

with tempfile.TemporaryDirectory(prefix="texeed-rich-reading-") as temporary:
    directory = Path(temporary)
    root = directory / "project"
    home = directory / "host"
    projects = home / "ai" / "projects"
    projects.mkdir(parents=True)
    root.mkdir()
    path = projects / (sha256(str(root).upper().encode()).hexdigest().upper() + ".json")
    extra = "含复合 emoji 👩🏽‍💻 以及 `$literal$`。\r\n\r\n| 标识 | 值 |\r\n| :--- | ---: |\r\n| 左 | $a|b$ |\r\n| 缺格 |"
    path.write_text(json.dumps(dict(ActiveConversationId="fixture-root", Conversations=[
        dict(Id="fixture-root", Title="Fixture", Permission=0,
             Turns=[turn("fixture-turn", fixture), turn("fixture-cross", cross), turn("fixture-extra", extra)])
    ]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home))

    def call(command, conversation="fixture-root", allowed=True, **fields):
        payload = dict(command=command, conversationId=conversation, root=str(root), **fields)
        result = subprocess.run(bridge, input=json.dumps(payload, ensure_ascii=False), env=env,
                                text=True, capture_output=True, timeout=35)
        assert result.returncode == 0, (command, result.stderr)
        response = json.loads(result.stdout)
        assert response["ok"] == allowed, (command, response)
        return response["result"] if allowed else response["error"]

    notebook = call("aiNotebook")
    original, citation, edge = first(notebook)["turns"]
    segment = original["segments"][0]
    assert segment["text"] == fixture
    details = segment["presentation"]
    inline, equation, cell_formula, local_ref = details["formulas"]
    assert inline["source"] == "x^2" and not inline["display"] and utf16(fixture, inline["start"], inline["length"]) == "$x^2$"
    assert equation["source"] == r"\frac{a}{b}=c" and equation["display"] and equation["number"] == "1"
    assert cell_formula["source"] == "a/b" and not cell_formula["display"]
    assert local_ref["reference"] == "eq:ratio" and local_ref["target"] == dict(
        turnId="fixture-turn", segmentId=segment["id"], offset=equation["start"], length=equation["length"])
    remote_ref = citation["segments"][0]["presentation"]["formulas"][0]
    assert remote_ref["target"] == local_ref["target"] and remote_ref["number"] == "1:1"
    table, = details["tables"]
    assert [[cell["text"] for cell in row] for row in table["rows"]] == [["项目", "值"], ["比例", "$a/b$"]]
    for row in table["rows"]:
        for cell in row:
            assert utf16(fixture, cell["start"], cell["length"]) == cell["text"]
    other = edge["segments"][0]["presentation"]
    assert len(other["formulas"]) == 1 and other["formulas"][0]["source"] == "a|b"
    left, right = other["tables"][0]["rows"][1]
    assert left["alignment"] == "left" and right["alignment"] == "right" and right["text"] == "$a|b$"
    missing = other["tables"][0]["rows"][2][1]
    assert missing["length"] == 0 and missing["text"] == ""
    print("PASS expected real fixture layout metadata, equation targets, code protection, raw pipes, CRLF, UTF-16 and empty cells")

    result = call("aiAnnotationAdd", annotation=dict(kind="answer", answer=select(segment, equation["start"]+2, 2)))
    math_note = first(result)["references"][-1]["answerAnchor"]
    assert math_note["previewKind"] == "formula" and math_note["previewSource"] == equation["source"]
    assert (math_note["offset"], math_note["length"]) == (equation["start"], equation["length"])

    start = table["rows"][0][0]["start"]
    last_cell = table["rows"][-1][-1]
    result = call("aiAnnotationAdd", annotation=dict(kind="answer", answer=select(segment, start, last_cell["start"]+last_cell["length"]-start)))
    table_note = first(result)["references"][-1]["answerAnchor"]
    assert table_note["previewTableMarkdown"] == utf16(fixture, table["start"], table["length"])

    result = call("aiAnnotationAdd", annotation=dict(kind="answer", answer=select(segment, 0, inline["start"]+inline["length"]+3)))
    mixed_note = first(result)["references"][-1]["answerAnchor"]
    assert [part["kind"] for part in mixed_note["previewParts"]] == ["text", "formula", "text"]
    assert mixed_note["previewParts"][1]["text"] == "x^2"

    born = call("aiBranch", answerSelection=select(segment, equation["start"], equation["length"]), preserveActiveConversation=True)
    branch_id = born["branchConversationId"]
    assert born["activeConversationId"] == "fixture-root"
    still_rendered = first(born)["turns"][0]["segments"][0]
    assert still_rendered["presentation"] == details
    link = next(link for link in first(born)["children"] if link["id"] == branch_id)
    assert link["anchor"]["offset"] == equation["start"]
    branch = next(conversation for conversation in born["conversations"] if conversation["id"] == branch_id)
    assert branch["references"][0]["protected"] and branch["branchAnchor"]["previewSource"] == equation["source"]
    print("PASS partial atomic annotation, complete table and mixed formula snapshots, and formula branch creation")

    snapshot = call("aiRevision", turnId="fixture-turn")
    paragraph = next(row for row in snapshot["rows"] if row["text"].startswith("看"))
    changed = modification(paragraph, "看 $x^3$ 和下面的推导。")
    result = call("aiRevisionCommit", turnId="fixture-turn", revisionVersion=snapshot["version"], revisionChanges=[changed])
    assert result["history"][-1]["author"] == "user"

    server = ThreadingHTTPServer(("127.0.0.1", 0), Responses)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        call("aiConfigure", aiProfile=dict(id="loopback", name="Mock", baseUrl=f"http://127.0.0.1:{server.server_port}/v1",
             model="fixture", reasoningEffort="", kind="responses"), activateProfile=True)
        proposal = call("aiRevisionPropose", turnId="fixture-turn", revisionVersion=result["version"],
             text="请改写第 1 轮：公式右侧加一并更新表格第一项", profileId="loopback")
        result = call("aiRevisionApply", turnId="fixture-turn", revisionVersion=proposal["version"],
             revisionChanges=proposal["changes"], revisionOperationId=proposal["operationId"])
        assert [item["author"] for item in result["history"]] == ["ai", "user", "ai"]
        assert len(Responses.received) == 1
    finally:
        server.shutdown()
        thread.join()
        server.server_close()

    notebook = call("aiNotebook")
    original, citation, _ = first(notebook)["turns"]
    revised, = original["segments"]
    inline, equation, cell_formula, local_ref = revised["presentation"]["formulas"]
    assert inline["source"] == "x^3" and equation["source"] == r"\frac{a}{b}=c+1"
    assert revised["presentation"]["tables"][0]["rows"][1][0]["text"] == "更新比例"
    assert local_ref["target"]["offset"] == equation["start"]
    assert revised["linkOffsets"][branch_id] == equation["start"] + equation["length"]
    reopened = next(conversation for conversation in notebook["conversations"] if conversation["id"] == branch_id)
    assert reopened["branchAnchor"]["previewSource"] == r"\frac{a}{b}=c"
    assert citation["segments"][0]["presentation"]["formulas"][0]["target"]["offset"] == equation["start"]
    print("PASS actual TeX validation of manual and mock AI revisions, live equation target and branch link remap, immutable original excerpt")
