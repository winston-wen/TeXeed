#!/usr/bin/env python3
"""Hold only the earlier edit in the first table and forward actual bridge responses."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

body = sys.stdin.buffer.read()
request = json.loads(body)
if request.get("command") == "markdownTableCell":
    gate = Path(os.environ["TEXEED_TABLE_HISTORY_GATE"])
    value = request.get("tableValue")
    if value == "已":
        (gate / "first-started").touch()
        deadline = time.monotonic() + 8
        while not (gate / "release").exists():
            if time.monotonic() > deadline:
                sys.exit("Timed out waiting for the first table edit")
            time.sleep(0.012)
    if value == "后":
        (gate / "second-started").touch()
sys.exit(subprocess.run([os.environ["TEXEED_TABLE_HISTORY_REAL_BRIDGE"]], input=body).returncode)
