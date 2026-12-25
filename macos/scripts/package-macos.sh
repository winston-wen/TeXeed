#!/bin/bash
# CI keeps the runner-signed app for verification. The user's local signing
# identity, installation path, and Dock are managed by publish-macos.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
app="artifacts/macos/TeXeed.app"
runtime="$app/Contents/Resources/Runtime"
out="artifacts/release"

version="$(python3 - "$app" <<'PY'
import json
import plistlib
import re
import sys
from pathlib import Path
from xml.etree import ElementTree

contents = Path(sys.argv[1]) / "Contents"
source = plistlib.loads(Path("src/TeXeed.Mac/Info.plist").read_bytes())
bundle = plistlib.loads((contents / "Info.plist").read_bytes())
for key in ("CFBundleShortVersionString", "CFBundleVersion", "CFBundleIdentifier"):
    if source[key] != bundle[key]:
        raise SystemExit(f"Stale macOS bundle: {key} does not match the source.")
version = bundle["CFBundleShortVersionString"]
if not re.fullmatch(r"\d+\.\d+\.\d+", version):
    raise SystemExit("Invalid macOS version.")
project = ElementTree.parse("src/TeXeed.Mac.Bridge/TeXeed.Mac.Bridge.csproj")
deps = json.loads((contents / "Resources/Runtime/TeXeed.Mac.Bridge.deps.json").read_bytes())
if project.findtext("./PropertyGroup/Version") != version or f"TeXeed.Mac.Bridge/{version}" not in deps["libraries"]:
    raise SystemExit("macOS bundle and Bridge versions differ.")
print(version)
PY
)"
tag="macos-v$version"
if [[ ${GITHUB_REF:-} == refs/tags/* && "$GITHUB_REF" != "refs/tags/$tag" ]]; then
    echo "Expected macOS tag $tag, got $GITHUB_REF" >&2
    exit 1
fi
arch="$(uname -m)"
for binary in "$app/Contents/MacOS/TeXeedMac" "$runtime/TeXeed.Mac.Bridge" "$runtime/TeXeed.Mac.MarkdownEdit.dylib"; do
    /usr/bin/lipo "$binary" -verify_arch "$arch"
done
/usr/bin/codesign --verify --deep --strict "$app"
mkdir -p "$out"
archive="TeXeed-$version-macos-$arch-ci-$(TZ=Asia/Shanghai date +%Y%m%d).zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$out/$archive"
(
    cd "$out"
    /usr/bin/unzip -tq "$archive"
    /usr/bin/shasum -a 256 "$archive" > "$archive.sha256"
    /usr/bin/shasum -a 256 -c "$archive.sha256"
)
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    printf 'version=%s\ntag=%s\narchive=%s\n' "$version" "$tag" "$archive" >> "$GITHUB_OUTPUT"
fi
echo "macOS CI verification package: macos/$out/$archive"
