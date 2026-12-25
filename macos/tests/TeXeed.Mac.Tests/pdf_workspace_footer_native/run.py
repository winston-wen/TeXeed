#!/usr/bin/env python3
"""Measure full PDF workspace-tab chrome using a six-page vector PDF."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import statistics
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
common = runpy.run_path(str(HERE.parent / "ai_viewport_native/run.py"))
ROOT, SOURCE, build = (common[k] for k in ("ROOT", "SOURCE", "build"))


def write_fixture(path):
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>",
               b"<< /Type /Pages /Count 6 /Kids [3 0 R 5 0 R 7 0 R 9 0 R 11 0 R 13 0 R] >>"]
    for i in range(6):
        stream = (f"q .18 .3 .21 RG 2 w 30 30 535.28 781.89 re S "
                  f"50 {100 + i * 53} m 545 {200 + i * 40} l S Q\n").encode()
        objects.extend([f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.28 841.89] /Contents {4 + 2*i} 0 R >>".encode(),
                        b"<< /Length " + str(len(stream)).encode() + b" >>\nstream\n" + stream + b"endstream"])
    data = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for n, item in enumerate(objects, 1):
        offsets.append(len(data))
        data.extend(f"{n} 0 obj\n".encode() + item + b"\nendobj\n")
    xref = len(data)
    data.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
    for offset in offsets[1:]:
        data.extend(f"{offset:010d} 00000 n \n".encode())
    data.extend(f"trailer\n<< /Root 1 0 R /Size {len(offsets)} >>\nstartxref\n{xref}\n%%EOF\n".encode())
    path.write_bytes(data)
    return sha256(data).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--probe", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="pdf-footer-"))
    print("Evidence:", run, flush=True)
    fixture = run / "six.pdf"
    hash_pdf = write_fixture(fixture)
    home = run / "home"
    home.mkdir()
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(home))
    candidate = args.probe or build(run, ROOT / SOURCE, "candidate", HERE / "Probe.swift")
    idx = 0

    def trial(binary, edition, theme):
        nonlocal idx
        idx += 1
        result = subprocess.run([binary, fixture, edition, theme], text=True, capture_output=True, timeout=25, env=env)
        (run / f"{idx}.log").write_text(result.stderr)
        if result.returncode != 0:
            raise RuntimeError(result.stderr)
        return json.loads(result.stdout.strip().splitlines()[-1])

    data = {"fixtureSha256": hash_pdf, "verification": {theme: trial(candidate, "candidate", theme)
                                                      for theme in ("dark", "light")}}
    print("PASS base and detached PDF status/layout, native scroll navigation, zoom and isolated reading state", flush=True)
    if args.baseline:
        archive = run / "baseline"
        archive.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", archive], input=subprocess.check_output(
            mac_history.archive(args.baseline, str(SOURCE)), cwd=ROOT), check=True)
        previous = build(run, archive / SOURCE, "before", HERE / "Probe.swift")
        pairs = []
        for i in range(args.pairs + 1):
            order = [("before", previous), ("candidate", candidate)]
            sample = {label: trial(bin, label, "dark") for label, bin in (order if i % 2 == 0 else reversed(order))}
            if i:
                pairs.append(sample)
            print("Pair", i, flush=True)
        keys = ("loadMs", "zoomDispatchMs", "zoomSettledMs", "dockSettledMs", "netHeapBytes")
        delta = {name: statistics.median(p["candidate"][name] - p["before"][name] for p in pairs) for name in keys}
        data.update(baseline=args.baseline, pairs=pairs, pairedMedianDelta=delta)
        print(json.dumps(delta))
    (run / "report.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
