#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"

dotnet="${DOTNET:-dotnet}"
if ! command -v "$dotnet" >/dev/null 2>&1; then
    if [[ -x "$repo/.dotnet/dotnet" ]]; then
        dotnet="$repo/.dotnet/dotnet"
    elif [[ -x "$repo/../.dotnet/dotnet" ]]; then
        dotnet="$repo/../.dotnet/dotnet"
    else
        echo '需要 .NET 10 SDK。请安装 SDK 或用 DOTNET 指定其可执行文件。' >&2
        exit 1
    fi
fi

case "$(uname -m)" in
    arm64) rid=osx-arm64 ;;
    x86_64) rid=osx-x64 ;;
    *) echo '当前 macOS 处理器架构不受支持。' >&2; exit 1 ;;
esac

swift_cache="$repo/artifacts/swift-macos"
destination="$repo/artifacts/macos"
mkdir -p "$destination"
staging="$(mktemp -d "$destination/.texeed-build.XXXXXXXX")"
runtime_pid=""
cleanup_staging() {
    # A failed Swift build must not remove a directory still used by dotnet.
    if [[ -n "$runtime_pid" ]]; then wait "$runtime_pid" || true; fi
    [[ "$staging" == "$destination"/.texeed-build.???????? && -d "$staging" && ! -L "$staging" ]] || return 1
    find "$staging" -xdev -depth -delete
}
trap cleanup_staging EXIT
bundle="$staging/TeXeed.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources/"{Runtime,Licenses,Assets/Fonts}

build_runtime() {
    "$dotnet" publish src/TeXeed.Mac.Bridge/TeXeed.Mac.Bridge.csproj --configuration Release \
        --runtime "$rid" --self-contained --output "$bundle/Contents/Resources/Runtime"
    "$dotnet" publish src/TeXeed.Mac.MarkdownEdit/TeXeed.Mac.MarkdownEdit.csproj --configuration Release \
        --runtime "$rid" --output "$staging/MarkdownEdit"
    cp "$staging/MarkdownEdit/TeXeed.Mac.MarkdownEdit.dylib" "$bundle/Contents/Resources/Runtime/"
}

# CI can build the independent runtime while Swift compiles the release app.
if [[ "${TEXEED_CI_PARALLEL_BUILD:-0}" == 1 ]]; then
    build_runtime &
    runtime_pid=$!
fi
swift build --package-path src/TeXeed.Mac --scratch-path "$swift_cache" --configuration release
swift_output="$(swift build --package-path src/TeXeed.Mac --scratch-path "$swift_cache" --configuration release --show-bin-path)"
cp "$swift_output/TeXeedMac" "$bundle/Contents/MacOS/"
if [[ -n "$runtime_pid" ]]; then
    wait "$runtime_pid"
    runtime_pid=""
else
    build_runtime
fi

cp src/TeXeed.Mac/Info.plist "$bundle/Contents/Info.plist"
cp THIRD-PARTY-NOTICES.md ../licenses/{dotnet-LICENSE.txt,dotnet-ThirdPartyNotices.txt,Markdig-LICENSE.txt,GitHub-Theme-LICENSE.txt} \
    "$bundle/Contents/Resources/Licenses/"
cp -R ../licenses/PDFium ../licenses/pdfium-binaries-LICENSE.txt "$bundle/Contents/Resources/Licenses/"
cp src/TeXeed.App/Assets/Fonts/{IBMPlexSans-Regular.otf,LICENSE-IBM-Plex.txt} "$bundle/Contents/Resources/Assets/Fonts/"
cp prototypes/ai-chat-v02/fonts/{CascadiaCode.ttf,CascadiaMono.ttf,LICENSE-Cascadia.txt} "$bundle/Contents/Resources/Assets/Fonts/"
cp prototypes/ai-chat-v02/fonts/{Noto-COLRv1.ttf,TeXeedEmojiPreview.ttf,TeXeedTwemojiVector.ttf,LICENSE-Noto-Emoji.txt,LICENSE-Noto-Emoji-Mono.txt,LICENSE-Emoji-Apache-2.0.txt,LICENSE-Twemoji-Art.txt} \
    "$bundle/Contents/Resources/Assets/Fonts/"
mkdir -p "$bundle/Contents/Resources/Assets/Emoji"
cp src/TeXeed.App/Assets/Emoji/{index.json,LICENSE-EMOJI-DATASOURCE.txt} "$bundle/Contents/Resources/Assets/Emoji/"
mkdir -p "$bundle/Contents/Resources/Assets/Cursors"
cp prototypes/ai-chat-v02/assets/ui-cursors/{pen,grab,grabbing,move}.svg "$bundle/Contents/Resources/Assets/Cursors/"
cp -R prototypes/ai-chat-v02/vendor/katex "$bundle/Contents/Resources/"
/usr/bin/python3 - "$bundle/Contents/Resources/ResearchNote" <<'PY'
import shutil
import sys

shutil.copytree("../examples/ResearchNote", sys.argv[1], symlinks=True, ignore=shutil.ignore_patterns(".texeed"))
PY

icon="src/TeXeed.App/Assets/TeXeed.png"
iconset="$staging/TeXeed.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    double="$((size * 2))"
    sips -z "$size" "$size" "$icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/TeXeed.icns"
cp "$icon" "$bundle/Contents/Resources/TeXeed.png"
cp src/TeXeed.App/Assets/TeXeed.ico "$bundle/Contents/Resources/TeXeed.ico"
/usr/bin/python3 scripts/macos_signing.py sign "$bundle"

app="$destination/TeXeed.app"
if [[ -e "$app" ]]; then
    mv "$app" "$staging/Previous.app"
fi
if ! mv "$bundle" "$app"; then
    if [[ -e "$staging/Previous.app" ]]; then mv "$staging/Previous.app" "$app"; fi
    exit 1
fi
echo "$app"
