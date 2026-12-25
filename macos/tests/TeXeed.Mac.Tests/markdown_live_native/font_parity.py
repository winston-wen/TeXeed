#!/usr/bin/env python3
"""Measure the Windows font fixture and verify rich editing against two AppKit builds."""

import argparse
from base64 import b64decode
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile

from run import ROOT, SWIFT_SOURCE, build_probe, prepare_sample

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


FIXTURE_SHA256 = "b3388e32d8c1b44305a1fdbd089eab9fb113ef8e04aa3fb0d7878a491e3c4435"
FIXTURE = b64decode(
    "MTIzIFdpaWkg8J+YgCDkuK0gQQ0K56ys5LqM6KGMIDQ1NiBXaWlpDQrmnKvo"
    "oYwgNzg5DQoNCk1hcmtkb3duIG9yZGluYXJ5IHBhcmFncmFwaCBXaWlpIEEg"
    "5LitIGFuZCAqZW1waGFzaXMqLg0K"
)


def launch(probe, file, environment, flags=()):
    result = subprocess.run([probe, file, *flags], env=environment, capture_output=True, text=True, timeout=45)
    log = result.stdout + result.stderr
    (file.parent / "run.log").write_text(log)
    if result.returncode or "Unable to simultaneously satisfy constraints" in log:
        raise RuntimeError(f"{file.parent}: {log}")
    return result.stdout


def verify_structures(variants, result, bridge):
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = []
        for name, sources in variants:
            folder = result / f"structures-{name}"
            folder.mkdir()
            build = pool.submit(build_probe, sources, folder, "Probe.swift", ("-O",), foreground=False)
            futures.append((name, folder, build))
    for name, folder, build in futures:
        file, env = prepare_sample(folder, bridge, image_fallback=True)
        file.write_bytes(file.read_bytes() + "\r\n独立公式 $a+b$ 与后文。\r\n".encode())
        expected_size = "15" if name == "before" else "16"
        output = launch(build.result(), file, env, ("--offscreen", expected_size))
        print(f"{name}: {output.strip()}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="8001a5e")
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, help="override with the exact Windows sample.MARKDOWN")
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/markdown-font-parity")
    parser.add_argument("--rounds", type=int, default=7)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be at least one")
    fixture = args.fixture.read_bytes() if args.fixture else FIXTURE
    if hashlib.sha256(fixture).hexdigest() != FIXTURE_SHA256:
        parser.error("--fixture must be the original UTF-8 CRLF Windows font fixture")
    bridge = args.bridge.resolve()
    if not os.access(bridge, os.X_OK):
        parser.error("--bridge must be executable")
    args.output.mkdir(parents=True, exist_ok=True)
    result = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="font-"))
    print("Evidence:", result, flush=True)
    history = result / "history"
    history.mkdir()
    archive = subprocess.check_output(mac_history.archive(args.baseline, str(SWIFT_SOURCE)), cwd=ROOT)
    subprocess.run(["tar", "-x", "-C", history], input=archive, check=True)
    variants = [("before", history), ("candidate", ROOT)]
    with ThreadPoolExecutor(max_workers=2) as pool:
        binaries = {name: pool.submit(build_probe, sources, result / f"binary-{name}", "FontProbe.swift", ("-O",), foreground=False)
                    for name, sources in variants}
    samples = []
    for index in range(args.rounds + 1):
        order = variants if index % 2 == 0 else reversed(variants)
        pair = {}
        for name, _ in order:
            folder = result / f"font-{index}-{name}"
            (folder / "home").mkdir(parents=True)
            file = folder / "sample.MARKDOWN"
            file.write_bytes(fixture)
            env = dict(os.environ, CFFIXED_USER_HOME=str(folder / "home"), TEXEED_HOME=str(folder / "core"),
                       TEXEED_MAC_BRIDGE=str(bridge))
            flags = ("--previous-size",) if name == "before" else ()
            pair[name] = json.loads(launch(binaries[name].result(), file, env, flags))
        for old, new in zip(pair["before"]["fonts"], pair["candidate"]["fonts"], strict=True):
            if any(old[key] != new[key] for key in ("body", "latin", "cjk", "emoji", "utf16Length")):
                raise RuntimeError(f"Font families or UTF-16 count changed at {new['stage']}: {old} → {new}")
        if index:
            samples.append(pair)
    report = {"baseline": args.baseline, "windowsOriginal": "2235abb", "fixtureSHA256": FIXTURE_SHA256,
              "warmupPairs": 1, "settleMs": 36, "samples": samples}
    (result / "paired.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print("PASS exact Windows font fixture, glyph faces, viewport, UTF-16 selection and Undo", flush=True)
    verify_structures(variants, result, bridge)


if __name__ == "__main__":
    main()
