"""Race independent Bridge processes. Only the temporary project is ever mutated."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

bridge = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix="texeed-multiwindow-") as directory:
    base = Path(directory).resolve()
    root, home = base / "同名项目", base / "state"
    root.mkdir()
    env = dict(os.environ, TEXEED_HOME=str(home))
    path = root / "main.tex"
    original = "\\documentclass{article}\n\\begin{document}original\\end{document}\n"
    path.write_text(original)
    identity = None

    def request(command, **fields):
        payload = dict(command=command, root=str(root), mainPath=str(path), directoryIdentity=identity, **fields)
        run = subprocess.run([bridge], input=json.dumps(payload), env=env, text=True, capture_output=True, timeout=30)
        return json.loads(run.stdout)

    def call(command, **fields):
        answer = request(command, **fields)
        assert answer["ok"], answer
        return answer["result"]

    identity = call("open")["directoryIdentity"]
    assert identity.startswith("directory:")
    def edit(text):
        return {str(path): dict(original=original, content=text)}
    with ThreadPoolExecutor(2) as jobs:
        replies = list(jobs.map(lambda text: request("save", changes=edit(text)), ["first", "second"]))
    assert sum(r["ok"] for r in replies) == 1 and "其他程序修改" in str(replies), replies
    assert path.read_text() == ("first" if replies[0]["ok"] else "second")
    cid = call("aiNotebook")["activeConversationId"]
    winner = dict(conversationId=cid, text="甲窗口", expectedDraft="")
    call("aiDraft", **winner)
    call("aiDraft", **winner)
    loser = dict(conversationId=cid, text="乙窗口", expectedDraft="")
    conflict = request("aiDraft", **loser)
    assert not conflict["ok"] and "另一窗口" in str(conflict), conflict
    loser["recoverDraftId"] = uuid.uuid4().hex
    for _ in range(2):
        snapshot = call("aiDraft", **loser)
        assert snapshot["activeConversationId"] == cid
        copies = {c["id"]: c["draft"] for c in snapshot["conversations"]}
        assert copies == {cid: "甲窗口", loser["recoverDraftId"]: "乙窗口"}, copies

    def current(book):
        return next(c for c in book["conversations"] if c["id"] == cid)

    upload = base / "材料.txt"
    upload.write_text("test")
    call("aiAttachmentAdd", conversationId=cid, attachments=[dict(kind="upload", path=str(upload))])
    added = current(call("aiAnnotationAdd", conversationId=cid, text="批注", annotation=dict(kind="source", sources=[
        dict(file="main.tex", startLine=1, endLine=1, offset=0, text=path.read_text(),
             revision=sha256(path.read_bytes()).hexdigest())])))
    reference = added["references"][0]["id"]
    options = dict(conversationId=cid, referenceId=reference, expectedEntries=added["entryVersions"])
    changed = current(call("aiAnnotationUpdate", text="修改", **options))
    assert not request("aiAnnotationUpdate", text="旧窗口", **options)["ok"]
    loser.update(recoverDraftId=uuid.uuid4().hex, expectedEntries=added["entryVersions"])
    assert not request("aiDraft", **loser)["ok"]
    loser["expectedEntries"] = changed["entryVersions"]
    result = call("aiDraft", **loser)
    restored = next(c for c in result["conversations"] if c["id"] == loser["recoverDraftId"])
    assert restored["references"][0]["text"] == "修改" and not restored["references"][0]["selected"]
    assert restored["attachments"] and not restored["attachments"][0]["selected"]
    assert current(result)["draft"] == "甲窗口"
    test = Path(__file__).parent
    probe = base / "layouts"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                    test.parents[1] / "src/TeXeed.Mac/Sources/TeXeedMac/ProjectDirectoryView.swift",
                    test / "parity_182_native/Layouts.swift", "-o", probe], check=True)
    subprocess.run([probe, root, home, identity], check=True, env=env)

    def contents():
        return {f: f.read_bytes() for f in root.rglob("*") if f.is_file()}
    before = contents()
    for cmd, options in [("open", {}), ("save", dict(changes=edit("lost"))), ("compile", {}),
                         ("aiProjectCreate", {}), ("setProjectName", dict(text="错误项目")),
                         ("renameProjectFile", {}), ("aiDraft", winner)]:
        refused = request(cmd, **options)
        assert not refused["ok"] and "移动或被替换" in str(refused), refused
    assert before == contents()
    identity = None
    assert call("aiNotebook")["activeConversationId"] != cid
    root = Path(str(root) + "-moved")
    assert call("aiNotebook")["activeConversationId"] == cid
    print("PASS competing source saves, draft conflict, idempotent recovery and stale project operations")
