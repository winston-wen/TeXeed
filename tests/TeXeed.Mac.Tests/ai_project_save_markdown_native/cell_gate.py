#!/usr/bin/env python3
"""Delay the actual Markdown cell edit command and forward every bridge response."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

payload = sys.stdin.buffer.read()
request = json.loads(payload)
gate = Path(os.environ["TEXEED_CELL_SAVE_GATE"])
if request.get("command") == "markdownTableCell":
    (gate / "entered.json").write_text(json.dumps({"value": request.get("tableValue")}))
    deadline = time.monotonic() + 12
    while not (gate / "release").is_file():
        if time.monotonic() >= deadline:
            sys.exit("Timed out awaiting the native save race fixture")
        time.sleep(0.012)
elif request.get("command") == "save":
    (gate / "bridge-save").touch()
sys.exit(subprocess.run([os.environ["TEXEED_CELL_SAVE_BRIDGE"]], input=payload).returncode)
