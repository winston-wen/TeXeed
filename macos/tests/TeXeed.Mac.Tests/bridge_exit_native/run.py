"""Probe one-shot Swift bridge process completion using only isolated children."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / "src/TeXeed.Mac/Sources/TeXeedMac"
with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    binary = folder / "probe"
    subprocess.run(["swiftc", "-swift-version", "5", "-whole-module-optimization", "-parse-as-library",
                    *sorted(p for p in sources.glob("*.swift") if p.name != "AppDelegate.swift"),
                    Path(__file__).with_name("Probe.swift"), "-o", binary], check=True, timeout=180)
    subprocess.run([binary, folder / "ready"], timeout=25, check=True,
                   env=dict(os.environ, TEXEED_MAC_BRIDGE=str(binary), TMPDIR=tmp))
    assert not list(folder.glob("TeXeed-*")), "Bridge left temporary files"
