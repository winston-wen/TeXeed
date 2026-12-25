#!/usr/bin/env python3
"""Serializes a selected project-resource bridge reply for the native race replay."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time


incoming = sys.stdin.buffer.read()
request = json.loads(incoming)
root = Path(os.environ["TEXEED_RESOURCE_SELECTION_GATE"])
armed = root / "armed"
identifier = None
if request["command"] == "readProjectFileSelection" and Path(request["path"]).name == "loose.pdf" and armed.is_file():
    identifier = armed.read_text()
    armed.unlink()

reply = subprocess.run([os.environ["TEXEED_RESOURCE_BRIDGE"]], input=incoming, stdout=subprocess.PIPE, check=True)
if identifier is not None:
    (root / f"started-{identifier}").touch()
    deadline = time.monotonic() + 10
    while not (root / f"release-{identifier}").exists():
        if time.monotonic() >= deadline:
            sys.exit("Timed out waiting for the native resource selection probe")
        time.sleep(0.008)
    (root / f"response-{identifier}").touch()
sys.stdout.buffer.write(reply.stdout)
