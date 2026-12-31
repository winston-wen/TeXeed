#!/bin/bash
# Run the shipping build and regression probes without installing the app.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != Darwin ]]; then
    echo 'TeXeed macOS CI requires macOS and Xcode.' >&2
    exit 1
fi

# The signing helper chooses ad hoc signing when this home has no local identity.
temp_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
profile="$(mktemp -d "$temp_root/texeed-ci.XXXXXXXX")"
cleanup_profile() {
    [[ "$profile" == "$temp_root"/texeed-ci.???????? && -d "$profile" && ! -L "$profile" ]] || return 1
    find "$profile" -xdev -depth -delete
}
trap cleanup_profile EXIT
export HOME="$profile" CFFIXED_USER_HOME="$profile" TEXEED_HOME="$profile/state"
export DOTNET_CLI_HOME="$profile" DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
export PYTHONUTF8=1 PYTHONUNBUFFERED=1 TEXEED_QUEUE_OFFSCREEN=1
unset PYTHONOPTIMIZE
app="$PWD/artifacts/macos/TeXeed.app"
runtime="$app/Contents/Resources/Runtime"
bridge="$runtime/TeXeed.Mac.Bridge"
tests=tests/TeXeed.Mac.Tests
out="$PWD/artifacts/ci"
export TEXEED_CI_SWIFT_BATCH=1

build_app() {
    swift --version
    "${DOTNET:-dotnet}" --version
    python3 --version
    TEXEED_CI_PARALLEL_BUILD=1 bash scripts/build-macos.sh
    /usr/bin/codesign --verify --deep --strict "$app"
    /usr/bin/codesign --display --verbose=2 "$app" 2>&1 | grep -Fx 'Signature=adhoc'

    # Resolve a Markdown heading through the C ABI used by the Swift app.
    python3 - "$runtime" <<'PY'
import ctypes
import sys
from pathlib import Path

runtime = Path(sys.argv[1])
ctypes.CDLL(str(runtime / "libpdfium.dylib"))
library = ctypes.CDLL(str(runtime / "TeXeed.Mac.MarkdownEdit.dylib"))
anchor = library.texeed_markdown_anchor_line
anchor.argtypes = [ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_int]
anchor.restype = ctypes.c_int
source = "# Intro\n\n## 中文标题\n".encode("utf-16-le")
key = "中文".encode("utf-16-le")
assert anchor(source, len(source) // 2, key, len(key) // 2) == 3
print("PASS bundled PDFium and Markdown NativeAOT")
PY
    "${DOTNET:-dotnet}" run --project ../prompts/tests -c Release -- macos "$bridge.dll"
}

test_bridge() {
    "${DOTNET:-dotnet}" run --project "$tests/chatgpt_oauth_probe" -c Release
    python3 "$tests/update_macos_dock.py"
    python3 "$tests/macos_publish.py" --built-app "$app"
    python3 scripts/ci-bridge.py "$bridge" \
        "$tests"/{ai_practice,ai_follow_up_queue,ai_steering,ai_context_memory,ai_connection,directory_workspace,workspace_safety,ai_prompt,ai_math_breaks}_bridge.py
}

test_queue() {
    python3 "$tests/ai_queue_native/run.py" "$bridge" --output "$out/queue"
}

test_table() {
    mkdir -p "$out"
    swiftc -swift-version 5 -parse-as-library src/TeXeed.Mac/Sources/TeXeedMac/CurrencyInput.swift \
        "$tests/parity_177_native/Typing.swift" -o "$out/typing"
    "$out/typing"
    python3 "$tests/markdown_table_context_native/run.py" --bridge "$bridge" --output "$out/table"
}

# Run all stages locally. The workflow reports each stage separately.
case "${1:-all}" in
    all) build_app; test_bridge; test_queue; test_table ;;
    build) build_app ;;
    bridge) test_bridge ;;
    queue) test_queue ;;
    table) test_table ;;
    *) echo "Expected all, build, bridge, queue or table" >&2; exit 2 ;;
esac
