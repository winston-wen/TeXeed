#!/usr/bin/env python3
"""Stage the already-pending queue after the hidden reader's startup recovery."""
import json
import os
from pathlib import Path
import subprocess
import sys

body = sys.stdin.buffer.read()
request = json.loads(body)
gate = Path(os.environ["TEXEED_UNLOCK_GATE"])
command = request["command"]
if command == "aiMathAssets" and any(item.get("source") == "z^2" for item in request.get("mathSpecs", [])):
    (gate / "formula-requested").touch()
if command == "aiFormUnlock":
    store = Path(os.environ["TEXEED_UNLOCK_QUEUE_BOOK"])
    book = json.loads(store.read_text())
    queue = json.loads((gate / "queued.json").read_text())
    book["Conversations"][0]["__texeed_followups_v1"] = queue
    staged = store.with_suffix(".queued.tmp")
    staged.write_text(json.dumps(book, ensure_ascii=False))
    staged.replace(store)
    (gate / "unlocks").touch()
sys.exit(subprocess.run([os.environ["TEXEED_UNLOCK_REAL_BRIDGE"]], input=body).returncode)
