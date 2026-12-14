"""Compare optimized queue dock probes built from the same fixture."""
from pathlib import Path
import json
import re
import subprocess
import sys
import zlib


def streams(file):
    pdf = file.read_bytes()
    assert not re.search(rb"/Subtype\s*/Image\b|AppleColorEmoji", pdf), file
    for raw in re.findall(rb"stream\r?\n(.*?)\r?\nendstream",pdf,re.S):
        try:
            yield zlib.decompress(raw)
        except zlib.error:
            continue


def check(folder):
    assert any(b" BT" in s for s in streams(folder / "emoji.pdf"))
    assert b"TeXeedTwemojiVector" in (folder / "emoji.pdf").read_bytes()
    for dark, ordinary, muted in [('true','fff1f3','c3b7b8'),('false','1f2328','656d76')]:
        for width in [824,344]:
            for name in ['heading','message','button']:
                path = folder / f"{name}-{width}-{dark}.pdf"
                data = b' '.join(s for s in streams(path) if b' BT' in s)
                colors = [bytes(round(float(x)*255) for x in rgb).hex()
                          for rgb in re.findall(rb'([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+sc\b', data)]
                assert (muted if name == 'heading' else ordinary) in colors, (path, colors)


def run(folder, name):
    proc = subprocess.run([folder/name, folder], capture_output=True, text=True, timeout=20)
    assert not proc.returncode and 'Unable to simultaneously satisfy constraints' not in proc.stderr, proc.stderr
    return json.loads(proc.stdout)


if __name__ == '__main__':
    folder = Path(sys.argv[1]).resolve()
    check(folder)
    pairs = []
    for i in range(8):
        order = ['before','candidate'] if i%2 else ['candidate','before']
        pair = {name:run(folder,name) for name in order}
        if i:
            pairs.append(pair)
    Path(sys.argv[2]).write_text(json.dumps(dict(settleMs=60,pairs=pairs), indent=2)+'\n')
