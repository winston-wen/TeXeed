#!/usr/bin/env python3
"""Hold the two individual cell edit requests until the native test releases them."""
import json
import os
from pathlib import Path
import subprocess
import sys
from time import monotonic, sleep

body = sys.stdin.buffer.read()
request = json.loads(body)
gate = Path(os.environ["TEXEED_MARKDOWN_WORKSPACE_GATE"])
key = {"已": "first", "已改": "second"}.get(request.get("tableValue"))
if request["command"] == "markdownTableCell" and key:
    (gate / f"{key}-started").touch()
    deadline = monotonic() + 8
    while not (gate / f"{key}-release").exists():
        if monotonic() > deadline:
            raise SystemExit(f"The {key} edit was never released")
        sleep(0.01)
result = subprocess.run([os.environ["TEXEED_MARKDOWN_REAL_BRIDGE"]], input=body)
sys.exit(result.returncode)
