"""Test directory identity and aliases through separate production bridge processes."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

bridge = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix="texeed-directory-") as directory:
    base = Path(directory).resolve()
    root = base / "原目录"
    root.mkdir()
    (root / "main.tex").write_text("\\documentclass{article}\n\\begin{document}TeX\\end{document}\n")
    (root / "note.md").write_text("# 笔记\n")
    env = dict(os.environ, TEXEED_HOME=str(base / "state"))

    def call(command, **options):
        data = json.dumps(dict(command=command, root=str(root), **options))
        result = subprocess.run([bridge], env=env, text=True, input=data, capture_output=True, check=True, timeout=15)
        reply = json.loads(result.stdout)
        assert reply['ok'], reply
        return reply['result']

    def open_file(name):
        project = call("open", mainPath=str(root / name))
        index = json.loads((root / ".texeed/workspace.json").read_text())
        assert index["Version"] == 1 and index["StorageId"] == index["MacStorageId"]
        return project["name"], index["StorageId"]

    name, identity = open_file("main.tex")
    assert name == root.name
    conversation = call("aiNotebook")["activeConversationId"]
    call("aiDraft", conversationId=conversation, text="未发送 👩‍💻")
    call("setProjectName", mainPath=str(root / "note.md"), text="  共享标题  ")
    assert open_file("main.tex") == ("共享标题", identity)
    root = root.rename(base / "新目录")
    assert open_file("note.md") == ("共享标题", identity)
    book = call("aiNotebook")
    assert book["activeConversationId"] == conversation and book["conversations"][0]["draft"] == "未发送 👩‍💻"
    call("setProjectName", mainPath=str(root / "main.tex"), text="")
    assert open_file("note.md") == ("新目录", identity)
    original = root
    for folder in ["副本", "原目录"]:
        root = Path(shutil.copytree(original, base / folder))
        title, copy_id = open_file("main.tex")
        assert title == folder and copy_id != identity
        copy = call("aiNotebook")
        assert copy["activeConversationId"] != conversation and not copy["conversations"][0]["draft"]
    root = original
    assert call("aiNotebook")["conversations"][0]["draft"] == "未发送 👩‍💻"
    print("PASS Markdown/TeX alias, reset, directory rename, copied index and reused path isolation")
