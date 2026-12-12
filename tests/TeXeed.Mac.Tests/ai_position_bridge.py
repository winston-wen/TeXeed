"""Alternate installed and candidate bridges on identical isolated notebooks."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from ai_history_bridge import conversation, digest, seed


def measure(base, binary, candidate):
    home, root = base / "home", base / "project"
    rows = []
    for i in range(5):
        item = conversation(f"c{i}", f"会话{i}", hour=i, draft=f"草稿{i}", question="题", answer="文" * 1000)
        item["Turns"] = [dict(item["Turns"][0], Id=f"c{i}-{j}") for j in range(100)]
        rows.append(item)
    path = seed(home, root, rows, "c0")
    original = path.read_bytes()
    position = Path(f"{path}.{digest('c2')}.position")

    def call(command, ok=True, **fields):
        data = json.dumps(dict(command=command, root=str(root), **fields))
        start = time.monotonic()
        result = subprocess.run(["/usr/bin/time", "-l", binary], input=data, text=True,
                                capture_output=True, timeout=30, check=True,
                                env=dict(os.environ, TEXEED_HOME=str(home)))
        elapsed = round(1000 * (time.monotonic() - start), 2)
        assert json.loads(result.stdout)["ok"] == ok, result.stdout[:200]
        rss = next(int(s.split()[0]) for s in result.stderr.splitlines() if "maximum resident" in s)
        return dict(ms=elapsed, peakRSS=rss)

    def write(offset, turn="c2-5", ok=True):
        return call("aiReadViewport", ok, conversationId="c2",
                    readingPosition=dict(turnId=turn, offset=offset, turnOffset=34))

    write(100)
    sample = write(120)
    if candidate:
        assert path.read_bytes() == original
        saved = position.read_bytes()
        assert json.loads(saved) == dict(TurnId="c2-5", Offset=120, TurnOffset=34)
        assert list(path.parent.glob("*.position")) == [position]
        write(130, "removed", False)
        assert path.read_bytes() == original and position.read_bytes() == saved
        call("aiHistoryDelete", historyIds=["c2"], historyOpenIds=["c0"])
        assert not position.exists()
        book = json.loads(path.read_bytes())
        assert book["FutureNotebook"]["opaque"] == [1, 2, 3]
        assert [c["Draft"] for c in book["Conversations"]] == ["草稿0", "草稿1", "草稿3", "草稿4"]
        sample["payloadBytes"] = len(saved)
    else:
        assert path.read_bytes() != original
        sample["payloadBytes"] = path.stat().st_size
    return sample


if __name__ == "__main__":
    results = {"before": [], "after": []}
    before, after = sys.argv[1:]
    for pair in range(6):
        for index in ([0, 1] if pair % 2 == 0 else [1, 0]):
            with tempfile.TemporaryDirectory() as folder:
                results[("before", "after")[index]].append(
                    measure(Path(folder).resolve(), (before, after)[index], bool(index)))
    print(json.dumps(results, indent=2))
