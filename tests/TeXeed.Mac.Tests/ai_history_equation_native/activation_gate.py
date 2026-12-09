#!/usr/bin/env python3
"""Hold the first history reply until the AppKit probe releases it."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time


data = sys.stdin.buffer.read()
request = json.loads(data)
bridge = os.environ["TEXEED_HISTORY_TEST_BRIDGE"]
gate = Path(os.environ["TEXEED_HISTORY_TEST_GATE"])
reply = subprocess.run([bridge], input=data, capture_output=True, check=False)
if request["command"] == "aiRevisionHistory" and request.get("turnId") == "history":
    (gate / "first-ready").touch()
    deadline = time.monotonic() + 15
    while not (gate / "release").exists() and time.monotonic() < deadline:
        time.sleep(0.015)
sys.stdout.buffer.write(reply.stdout)
sys.stderr.buffer.write(reply.stderr)
sys.exit(reply.returncode)
