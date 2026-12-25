#!/usr/bin/env python3
"""Copy verified KUMA reference fonts into TeXeed's private font directory."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import tempfile

ROOT = Path(__file__).resolve().parent.parent
FONTS = {
    "SarasaMonoSC-Light.ttf": "a34e473e9716c82bc7aa89cc68fdf3fc7ab1c1d674a6eb32119b6f5b10d707ea",
    "SarasaMonoSC-Regular_0.ttf": "5abab4b83d0c21cbd371162f00f8bcdfc8c1a4003c1a2153580b5db45e64934a",
    "SourceHanSerif.ttc": "85cc634fa228286ca307803bbb4ca61f61fa821b3ed573f4f07c6f0c064426b5",
}
LICENSES = ("Sarasa-Gothic-OFL.txt", "Source-Han-Serif-OFL.txt")


def sha256(file):
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Directory of source files received from KUMA")
    parser.add_argument("--texeed-home", type=Path, default=Path(os.environ.get("TEXEED_HOME") or
                        Path.home() / "Library/Application Support/TeXeed"))
    args = parser.parse_args()
    destination = args.texeed_home / "Fonts/AIParity"
    assets = {name: (args.source / name, expected) for name, expected in FONTS.items()}
    assets.update({name: (ROOT / "licenses" / name, sha256(ROOT / "licenses" / name)) for name in LICENSES})
    for name, (source, expected) in assets.items():
        if sha256(source) != expected:
            parser.error(f"{source}: SHA-256 mismatch")
        target = destination / name
        if target.is_symlink() or target.exists() and sha256(target) != expected:
            parser.error(f"Will not replace a different existing file: {target}")
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".import-", dir=destination) as staging:
        for name, (source, expected) in assets.items():
            path = Path(staging) / name
            shutil.copyfile(source, path)
            if sha256(path) != expected:
                parser.error(f"{source} changed during import")
        for name, (_, expected) in assets.items():
            target = destination / name
            try:
                os.link(Path(staging) / name, target)
            except FileExistsError:
                if target.is_symlink() or sha256(target) != expected:
                    parser.error(f"Will not replace a different existing file: {target}")
            print(f"{expected}  {target}")


if __name__ == "__main__":
    main()
