#!/usr/bin/python3
import json, os, subprocess, sys, time
from pathlib import Path
raw=sys.stdin.buffer.read()
request=json.loads(raw)
gate=Path(os.environ['TEXEED_AUX_GATE'])
target=request.get('mainPath') or ''
opening_aux = request.get('command') == 'open' and target.endswith('/A/extra.tex')
if opening_aux:
    gate.with_suffix('.observed').touch()
    deadline=time.monotonic()+13
    while not gate.with_suffix('.release').is_file():
        if time.monotonic()>=deadline:
            print(json.dumps(dict(ok=False,error="Test gate timed out")),flush=True)
            sys.exit(2)
        time.sleep(.015)
if (os.environ.get('TEXEED_OVERLAP_OPEN') == '1' and request.get('command') == 'open'
        and target.endswith('/C/main.tex') and gate.with_suffix('.observed').is_file()):
    # The first preflight lookup of C precedes A; this later read is the actual competing open.
    gate.with_suffix('.overlap').touch()
    gate.with_suffix('.release').touch()
    until=time.monotonic()+2
    while not gate.with_suffix('.aux-result').is_file() and time.monotonic()<until:
        time.sleep(.015)
    time.sleep(.18)
binary=os.environ['TEXEED_ORIGINAL_BRIDGE']
result=subprocess.run([binary],input=raw,stdout=sys.stdout.buffer,stderr=sys.stderr.buffer)
if opening_aux:
    gate.with_suffix('.aux-result').touch()
sys.exit(result.returncode)
