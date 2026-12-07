#!/bin/bash
set -euo pipefail

# Install an optional runtime only in TeXeed's per-user directory. No shell grants
# are created here. TeXeed can also use an independently installed PowerShell.
version=7.6.9
case "$(uname -m)" in
    arm64) arch=arm64; digest=A1C7E98AC403DA4BE5BA75C1C5855AF272DE7787A91D478C4267466FE58FC1AF ;;
    x86_64) arch=x64; digest=A5AA2308A7E9664510A5C93D5B337FD524FF7DC14B8A637FB6144A2BBAA298AE ;;
    *) echo '当前 CPU 架构没有受支持的 PowerShell 夹具版本。' >&2; exit 1 ;;
esac

root="$HOME/Library/Application Support/TeXeed/PowerShell"
final="$root/$version"
if [[ -e "$root/pwsh" || -L "$root/pwsh" ]]; then
    echo "已存在 TeXeed PowerShell 入口，保留：$root/pwsh"
    exit 0
fi
mkdir -p "$root"
staging="$(mktemp -d "$root/.prepare.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
archive="${1:-$staging/powershell.tar.gz}"
if [[ $# -eq 0 ]]; then
    curl -fsSL --connect-timeout 15 --max-time 900 \
        "https://github.com/PowerShell/PowerShell/releases/download/v$version/powershell-$version-osx-$arch.tar.gz" \
        -o "$archive"
fi
printf '%s  %s\n' "$(printf %s "$digest" | tr '[:upper:]' '[:lower:]')" "$archive" | shasum -a 256 -c
mkdir "$staging/runtime"
tar -xzf "$archive" -C "$staging/runtime"
POWERSHELL_TELEMETRY_OPTOUT=1 POWERSHELL_UPDATECHECK=Off "$staging/runtime/pwsh" -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()'
if [[ -e "$final" || -L "$final" ]]; then
    echo "已存在版本目录 $final，未覆盖。" >&2
    exit 1
fi
mv "$staging/runtime" "$final"
ln -s "$version/pwsh" "$root/pwsh"
echo "TeXeed 的 PowerShell 已安装：$root/pwsh"
