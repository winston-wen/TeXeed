#!/usr/bin/env python3
"""Hold the first sibling read until the native source tab has been chosen again."""
import json
import os
from pathlib import Path
import subprocess
import sys
from time import monotonic, sleep

body = sys.stdin.buffer.read()
request = json.loads(body)
gate = Path(os.environ["TEXEED_MARKDOWN_WORKSPACE_GATE"])
started = gate / "started"
hold = request["command"] == "read" and Path(request["path"]).name == "sibling.md" and not started.exists()
if hold:
    started.touch()
    deadline = monotonic() + 8
    while not (gate / "release").exists():
        if monotonic() > deadline:
            raise SystemExit("Sibling read was never released")
        sleep(0.01)
result = subprocess.run([os.environ["TEXEED_MARKDOWN_REAL_BRIDGE"]], input=body)
if hold:
    (gate / "responded").touch()
sys.exit(result.returncode)
