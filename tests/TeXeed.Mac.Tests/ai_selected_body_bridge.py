"""Compare a single tab with the complete notebook and exercise background saves."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from ai_history_bridge import conversation, seed, digest


def check(before, after, base, scoped_baseline=False):
    home, root = base / "home", base / "project"
    rows = []
    for i in range(5):
        row = conversation(f"c{i}", f"标题{i}", hour=i, draft=f"草稿{i}", question="题",
                           answer=f"答案{i}" + "文" * 997, parent="c0" if i else None)
        row["Turns"] = [dict(row["Turns"][0], Id=f"c{i}-{j}") for j in range(100)]
        rows.append(row)
    path = seed(home, root, rows, "c0")

    def call(binary, command="aiNotebook", selected=True, target="c2", **fields):
        data = dict(command=command, root=str(root), selectedBodyOnly=selected, **fields)
        if target is not None:
            data.update(conversationId=target, preserveActiveConversation=True)
        start = time.monotonic()
        result = subprocess.run(["/usr/bin/time", "-l", binary], input=json.dumps(data), text=True,
                                capture_output=True, timeout=45, check=True,
                                env=dict(os.environ, TEXEED_HOME=str(home)))
        elapsed = round(1000 * (time.monotonic() - start), 2)
        payload = json.loads(result.stdout)
        assert payload["ok"], str(payload)[:200]
        rss = next(int(s.split()[0]) for s in result.stderr.splitlines() if "maximum resident" in s)
        return payload["result"], dict(ms=elapsed, peakRSS=rss, responseBytes=len(result.stdout.encode()))

    full, _ = call(before, selected=False)
    expected = [c for c in full["conversations"] if c["id"] == "c2"]
    relations, _ = call(after, "aiRelations", target=None)
    assert len(relations) == 5 and relations[2]["parentConversationId"] == "c0"
    samples = {"before": [], "after": []}
    for pair in range(7):
        for name in (list(samples) if pair % 2 else reversed(samples)):
            scoped = scoped_baseline or name == "after"
            book, sample = call(after if name == "after" else before, selected=scoped)
            assert book["activeConversationId"] == "c0"
            if scoped:
                assert book["conversations"] == expected and book["relations"] == relations
            else:
                assert len(book["conversations"]) == 5
            if pair:
                samples[name].append(sample)
    for command, fields in [("aiDraft", dict(text="修改草稿")), ("aiPreference", dict(model="probe"))]:
        saved, _ = call(after, command, **fields)
        assert saved["activeConversationId"] == "c0" and saved["relations"] == relations
        assert len(saved["conversations"]) == 1 and saved["conversations"][0]["draft"] == "修改草稿"
    active, _ = call(after, target=None)
    assert [c["id"] for c in active["conversations"]] == ["c0"]
    new, _ = call(after, "aiNew", target=None)
    assert len(new["relations"]) == 6 and [c["id"] for c in new["conversations"]] == [new["activeConversationId"]]
    reopened, _ = call(after, selected=False)
    assert len(reopened["conversations"]) == 6
    disk = json.loads(path.read_bytes())
    assert disk["FutureNotebook"]["opaque"] == [1, 2, 3]
    for c in disk["Conversations"]:
        if c["Id"] == new["activeConversationId"]:
            continue
        original = rows[int(c["Id"][1:])]
        assert c["Draft"] == ("修改草稿" if c["Id"] == "c2" else original["Draft"])
        assert [t["Answer"] for t in c["Turns"]] == [t["Answer"] for t in original["Turns"]]
    journal = Path(str(path) + ".pending." + digest("c3"))
    recovered = dict(rows[3]["Turns"][0], Id="interrupted", Question="恢复问题", Answer="")
    journal.write_text(json.dumps(dict(ConversationId="c3", Title="标题3", Turn=recovered)))
    assert call(after, target="c3")[0]["conversations"][0]["turns"][-1]["id"] == "interrupted"
    assert journal.exists()
    journal.unlink()
    # A future turn encoding in an unrelated tab must not prevent opening this one.
    closed = next(c for c in disk["Conversations"] if c["Id"] == "c4")
    closed["Turns"][0]["CreatedAt"] = {"future": 1}
    path.write_text(json.dumps(disk))
    snapshot = path.read_bytes()
    assert len(call(after, "aiRelations", target=None)[0]) == 6
    assert call(after)[0]["conversations"][0]["draft"] == "修改草稿"
    call(after, "aiReadViewport", readingPosition=dict(offset=40, turnId="c2-1", turnOffset=4))
    assert call(after)[0]["conversations"][0]["readingPosition"]["offset"] == 40
    for fields in [dict(conversationId="c4"), dict(conversationId="c2", preserveActiveConversation=False)]:
        result = subprocess.run([after], input=json.dumps(dict(command="aiNotebook", root=str(root),
                                selectedBodyOnly=True, **fields)), text=True, capture_output=True,
                                env=dict(os.environ, TEXEED_HOME=str(home)), timeout=45)
        assert not json.loads(result.stdout)["ok"] and path.read_bytes() == snapshot
    return samples


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        print(json.dumps(check(*sys.argv[1:3], Path(folder).resolve(), "--scoped-baseline" in sys.argv), indent=2))
