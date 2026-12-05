#!/usr/bin/env python3
"""Record real bridge save receipts and hold the selected TeX save before it starts."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from time import monotonic, monotonic_ns, sleep


payload = sys.stdin.buffer.read()
request = json.loads(payload)
bridge = os.environ["TEXEED_RENAME_REAL_BRIDGE"]
trace = Path(os.environ["TEXEED_RENAME_TRACE"])


def record(name, **fields):
    response = dict(timestamp=monotonic_ns(), **fields)
    pending = trace / (name + ".tmp")
    pending.write_text(json.dumps(response, ensure_ascii=False))
    pending.rename(trace / (name + ".json"))


if request["command"] != "save":
    # The compile bridge must receive the application's cancellation signal directly.
    with tempfile.TemporaryFile() as original_input:
        original_input.write(payload)
        original_input.seek(0)
        os.dup2(original_input.fileno(), sys.stdin.fileno())
        os.execv(bridge, [bridge])

files = {Path(path).name: change for path, change in request["changes"].items()}
name = next(iter(files))
receipt = f"save-{name}-{os.getpid()}"
record(receipt + "-started", files=files)
if "main.tex" in files and (trace / "hold-tex-save").is_file():
    deadline = monotonic() + 15
    while not (trace / "release-tex-save").exists():
        if monotonic() >= deadline:
            sys.exit("The native rename probe did not release the TeX save")
        sleep(0.01)
result = subprocess.run([bridge], input=payload, capture_output=True, timeout=20)
response = json.loads(result.stdout)
record(receipt + "-finished", ok=response["ok"], error=response.get("error"), files=sorted(files))
sys.stderr.buffer.write(result.stderr)
sys.stdout.buffer.write(result.stdout)
sys.exit(result.returncode)
