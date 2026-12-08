#!/usr/bin/env python3
"""Hold the fixture's formula or unlock write and forward other bridge work."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

request = sys.stdin.buffer.read()
message = json.loads(request)
gate = Path(os.environ["TEXEED_UNLOCK_GATE"])
command = message.get("command")
if command == "aiMathAssets" and any(spec.get("source") == "z^2" for spec in message.get("mathSpecs", [])):
    (gate / "formula-requested").touch()
    release = gate / "release"
    deadline = time.monotonic() + 12
    while not release.exists() and time.monotonic() < deadline:
        time.sleep(0.015)
    if release.is_file() and release.read_text() == "fail":
        print(json.dumps({"ok": False, "error": "夹具公式排版失败"}))
        sys.exit(1)
if command == "aiFormUnlock":
    with (gate / "unlocks").open("a") as calls:
        calls.write("unlock\n")
    if (gate / "hold-unlock").is_file():
        release = gate / "release-unlock"
        deadline = time.monotonic() + 12
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.015)
        if not release.is_file() or release.read_text() == "fail":
            print(json.dumps({"ok": False, "error": "夹具写入失败"}))
            sys.exit(1)
bridge = os.environ["TEXEED_UNLOCK_REAL_BRIDGE"]
sys.exit(subprocess.run([bridge], input=request).returncode)
