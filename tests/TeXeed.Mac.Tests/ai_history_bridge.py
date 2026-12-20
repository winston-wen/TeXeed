#!/usr/bin/env python3
"""Check history scope, ordering, explicit mutations, and draft/recovery safety."""

import argparse
from datetime import datetime, timedelta, timezone
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile


REPO = Path(__file__).resolve().parents[2]
DEFAULT_BRIDGE = REPO / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"


def digest(value):
    return sha256(value.encode()).hexdigest().upper()


def stamp(hour):
    return (datetime(2026, 12, 5, tzinfo=timezone.utc) + timedelta(hours=hour)).isoformat()


def conversation(identity, title, *, hour=None, question="", answer="", draft="", parent=None):
    value = {"Id": identity, "Title": title, "Draft": draft, "UpdatedAt": stamp(20), "Permission": 0,
             "ParentConversationId": parent, "FutureConversation": {"preserve": True}, "Entries": []}
    value["Turns"] = [] if hour is None else [
        {"Id": identity + "-turn", "Question": question, "Answer": answer, "CreatedAt": stamp(hour),
         "SentAt": stamp(hour), "Segments": []}
    ]
    return value


def seed(home, root, conversations, active):
    root.mkdir()
    storage = home / "ai/projects"
    storage.mkdir(parents=True, exist_ok=True)
    path = storage / (digest(str(root).upper()) + ".json")
    path.write_text(json.dumps({"ActiveConversationId": active, "Conversations": conversations,
                                "FutureNotebook": {"opaque": [1, 2, 3]}}, ensure_ascii=False))
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", nargs="?", type=Path, default=DEFAULT_BRIDGE)
    parser.add_argument("--native", type=Path, help="also exercise AppKit and save the snapshot in this folder")
    args = parser.parse_args()
    bridge = args.bridge.resolve()
    command = [os.environ.get("DOTNET", "dotnet"), str(bridge)] if bridge.suffix == ".dll" else [str(bridge)]
    with tempfile.TemporaryDirectory(prefix="texeed-ai-history-") as temporary:
        base = Path(temporary).resolve()
        home = base / "home"
        root = base / "one"
        other = base / "two"
        solo = base / "solo"
        env = dict(os.environ, TEXEED_HOME=str(home))

        def call(name, *, project=root, ok=True, **fields):
            result = subprocess.run(command, input=json.dumps(dict(command=name, root=str(project), **fields)), env=env,
                                    capture_output=True, text=True, timeout=15, check=True)
            payload = json.loads(result.stdout)
            assert payload["ok"] == ok, payload
            return payload["result"] if ok else payload["error"]

        def erase(*ids, opened=(), ok=True, project=root):
            return call("aiHistoryDelete", project=project, ok=ok, historyIds=ids, historyOpenIds=opened)

        rows = [conversation(f"sent-{i}", f"已发送 {i}", hour=i, question=f"Question {i}", answer=f"Answer {i}")
                for i in range(1, 8)]
        rows += [
            conversation("active", "当前草稿", draft="用户未送出的逐字输入"),
            conversation("closed", "待删草稿", draft="此项由用户明确选定"),
            conversation("branch", "保留追问", parent="closed", draft="追问草稿"),
            conversation("graphemes", "👩‍💻" * 18, hour=8, question="旧问题")
        ]
        path = seed(home, root, rows, "active")
        other_path = seed(home, other, [conversation("closed", "另一个项目", draft="不可删除")], "closed")
        solo_path = seed(home, solo, [conversation("only", "唯一会话", draft="明确选定")], "only")
        unmodified = path.read_bytes()
        catalog = call("aiHistory")
        assert catalog["activeConversationId"] == "active"
        assert set(catalog["allIds"]) == {row["Id"] for row in rows}
        assert [row["id"] for row in catalog["recent"]] == ["graphemes", "sent-7", "sent-6", "sent-5", "sent-4", "sent-3", "sent-2", "sent-1"]
        assert catalog["recent"][0]["tabTitle"] == "👩‍💻" * 15 + "…"
        assert {row["id"] for row in call("aiHistory", query=" aNsWeR 3 ")["matches"]} == {"sent-3"}
        assert {row["id"] for row in call("aiHistory", query="question 2")["matches"]} == {"sent-2"}
        assert {row["id"] for row in call("aiHistory", query="当前草稿")["matches"]} == {"active"}
        assert call("aiHistory", query="用户未送出的逐字输入")["matches"] == []
        assert call("aiHistory", project=other)["matches"][0]["title"] == "另一个项目"
        assert call("aiHistory", historyRecentOnly=True)["matches"] == []
        assert path.read_bytes() == unmodified

        assert call("aiFocusConversation", conversationId="sent-7") is True
        assert call("aiFocusConversation", conversationId="sent-7") is True
        call("aiDraft", conversationId="sent-6", text="并行草稿", preserveActiveConversation=True)
        assert call("aiHistory")["activeConversationId"] == "sent-7"
        assert call("aiNotebook", conversationId="active", preserveActiveConversation=True)["activeConversationId"] == "sent-7"
        assert call("aiFocusConversation", conversationId="active") is True
        unmodified = path.read_bytes()

        assert "已打开" in erase("closed", "active", opened=["active"], ok=False)
        assert "已更新" in erase("closed", "missing", ok=False)
        assert path.read_bytes() == unmodified
        renamed = call("aiHistoryRename", conversationId="sent-1", text="  更新名称  ")
        assert renamed["renamed"]["title"] == "更新名称"
        assert [row["id"] for row in call("aiHistory", historyRecentOnly=True)["recent"]] == [
            "graphemes", "sent-7", "sent-6", "sent-5", "sent-4", "sent-3", "sent-2", "sent-1"
        ]
        assert "200" in call("aiHistoryRename", conversationId="sent-1", text="x" * 201, ok=False)

        journal = Path(str(path) + ".pending." + digest("closed"))
        journal.write_text(json.dumps({"ConversationId": "closed", "Title": "待删草稿",
                                       "Turn": {"Id": "pending-turn", "Question": "恢复问题", "Answer": "",
                                                "CreatedAt": stamp(9)}}))
        assert "待恢复" in erase("closed", "sent-2", ok=False)
        assert journal.exists()
        journal.unlink()

        send_lock = Path(str(path) + ".send-" + digest("closed"))
        with send_lock.open("ab") as other_writer:
            fcntl.flock(other_writer, fcntl.LOCK_EX)
            assert "仍在处理" in erase("closed", "sent-2", ok=False)
        deleted = erase("closed", "sent-2")
        assert set(deleted["deletedIds"]) == {"closed", "sent-2"}
        assert deleted["activeConversationId"] == "active"
        stored = json.loads(path.read_text())
        remaining = {row["Id"]: row for row in stored["Conversations"]}
        assert "closed" not in remaining and "sent-2" not in remaining
        assert remaining["active"]["Draft"] == "用户未送出的逐字输入"
        assert remaining["branch"]["ParentConversationId"] == "closed" and remaining["branch"]["Draft"] == "追问草稿"
        assert remaining["branch"]["FutureConversation"] == {"preserve": True}
        assert stored["FutureNotebook"] == {"opaque": [1, 2, 3]}
        assert remaining["sent-6"]["Draft"] == "并行草稿"
        assert json.loads(other_path.read_text())["Conversations"][0]["Draft"] == "不可删除"
        erase("only", project=solo)
        replacement = json.loads(solo_path.read_text())
        [blank] = replacement["Conversations"]
        assert blank["Id"] == replacement["ActiveConversationId"] and blank["Title"] == "新对话"
        assert not blank["Draft"] and not blank["Turns"]
        print("PASS project history scope, title/question/answer search, recent sends, rename, atomic deletion and draft recovery")
        if args.native:
            native_root = base / "native"
            seed(home, native_root, [
                conversation(f"fixture-{index}", f"会话 {index}", hour=75 - index,
                             question=f"问题_{index}", answer=f"回答_{index}", draft=f"草稿_{index}")
                for index in range(75)
            ], "fixture-0")
            run_native(args.native.resolve(), bridge, native_root, env)


def run_native(output, bridge, root, env):
    source_dir = REPO / "src/TeXeed.Mac/Sources/TeXeedMac"
    files = [str(path) for path in sorted(source_dir.glob("*.swift")) if path.name != "AppDelegate.swift"]
    output.mkdir(parents=True, exist_ok=True)
    binary = output / "AIHistoryNative"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *files,
                    str(Path(__file__).with_name("AIHistoryNative.swift")), "-o", str(binary)], check=True, timeout=180)
    if bridge.suffix == ".dll":
        runner = output / "Bridge"
        import shlex
        import stat
        runner.write_text("#!/bin/sh\nexec " + shlex.join([os.environ.get("DOTNET", "dotnet"), str(bridge)]) + "\n")
        runner.chmod(runner.stat().st_mode | stat.S_IXUSR)
        bridge = runner
    result = subprocess.run([str(binary), str(root), str(output)], env=dict(env, TEXEED_MAC_BRIDGE=str(bridge)),
                            capture_output=True, text=True, timeout=30)
    text = result.stdout + result.stderr
    (output / "native.log").write_text(text)
    print(text, end="")
    result.check_returncode()
    if "PASS native AI history" not in result.stdout:
        raise AssertionError("The AppKit history fixture exited before the last assertion")


if __name__ == "__main__":
    main()
