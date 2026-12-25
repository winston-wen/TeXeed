#!/usr/bin/env python3
"""Inject a draft or commit failure before the real bridge writes the test notebook."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time


def main():
    payload = sys.stdin.buffer.read()
    request = json.loads(payload)
    gate = Path(os.environ["TEXEED_REVISION_TEST_GATE"])
    command = request["command"]
    if command in ("aiRevisionDraft", "aiRevisionCommit"):
        denied = (gate / ("fail-" + command)).exists()
        with (gate / "writes.jsonl").open("a", encoding="utf-8") as log:
            print(json.dumps({"denied": denied, "request": request}, ensure_ascii=False), file=log)
        if denied:
            (gate / ("denied-" + command)).touch()
            print(json.dumps({"ok": False, "error": "模拟整理存盘故障"}, ensure_ascii=False))
            return 0
        stage = "draft" if command == "aiRevisionDraft" else "commit"
        if (gate / ("hold-" + stage)).exists():
            (gate / (stage + "-awaiting-release")).touch()
            for _ in range(500):
                if not (gate / ("hold-" + stage)).exists():
                    break
                time.sleep(0.02)
            else:
                print(json.dumps({"ok": False, "error": "探针未放行整理稿保存"}, ensure_ascii=False))
                return 0
    return subprocess.run([os.environ["TEXEED_REVISION_TEST_BRIDGE"], *sys.argv[1:]], input=payload).returncode


if __name__ == "__main__":
    sys.exit(main())
