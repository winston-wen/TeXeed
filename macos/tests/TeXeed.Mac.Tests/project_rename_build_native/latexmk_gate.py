#!/usr/bin/env python3
"""Hold a real latexmk child so native rename cancellation has a live compiler target."""

import json
import os
from pathlib import Path
import signal
import subprocess
import sys
from time import monotonic, monotonic_ns, sleep


latexmk = os.environ["TEXEED_RENAME_REAL_LATEXMK"]
trace = Path(os.environ["TEXEED_RENAME_TRACE"])
arguments = [latexmk, *sys.argv[1:]]
if not (trace / "hold-latexmk").exists() or (trace / "latexmk-held.json").exists():
    os.execv(latexmk, arguments)

child = subprocess.Popen(arguments)
os.kill(child.pid, signal.SIGSTOP)
_, status = os.waitpid(child.pid, os.WUNTRACED)
if not os.WIFSTOPPED(status):
    sys.exit("The real launcher exited before the probe could hold it")
pending = trace / "latexmk-held.tmp"
pending.write_text(json.dumps(dict(wrapper=os.getpid(), pid=child.pid, timestamp=monotonic_ns())))
pending.rename(trace / "latexmk-held.json")
try:
    deadline = monotonic() + 15
    while not (trace / "release-latexmk").exists():
        if monotonic() >= deadline:
            sys.exit("The rename probe did not cancel or release the held compiler")
        sleep(0.01)
    os.kill(child.pid, signal.SIGCONT)
    sys.exit(child.wait(timeout=10))
finally:
    if child.poll() is None:
        child.kill()
        child.wait()
