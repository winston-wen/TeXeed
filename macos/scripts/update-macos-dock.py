#!/usr/bin/python3
"""Refresh an existing TeXeed Dock pin without changing its position."""

import argparse
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import time
import zlib
from urllib.parse import unquote, urlsplit


DOMAIN = "com.apple.dock"
KEY = "persistent-apps"
BUNDLE_ID = "TeXeed.Desktop"
DEFAULTS = "/usr/bin/defaults"


def tile_path(data):
    value = data.get("file-data", {}).get("_CFURLString", "")
    parts = urlsplit(value)
    if parts.scheme == "file" and parts.netloc in ("", "localhost"):
        return Path(unquote(parts.path))
    if value.startswith("/"):
        return Path(value)
    return None


def pin_index(tiles, app):
    matches = []
    for index, tile in enumerate(tiles):
        data = tile.get("tile-data", {})
        bundle = data.get("bundle-identifier")
        if tile.get("tile-type") == "file-tile" and (
                bundle == BUNDLE_ID or (not bundle and tile_path(data) == app)):
            matches.append(index)
    if len(matches) > 1:
        raise ValueError("程序坞有多个 TeXeed 固定项，未更改其排列。")
    return matches[0] if matches else None


def icon_guid(tiles, index, icon):
    # The Dock can keep the old image under the tile GUID after a same-path
    # replacement. A repeat installation of the same icon should be a no-op.
    taken = {tile.get("GUID") for i, tile in enumerate(tiles) if i != index}
    value = zlib.crc32(icon)
    while not value or value in taken:
        value = (value + 1) & 0xffffffff
    return value


def updated_tiles(tiles, app, refresh=False, *, icon=None):
    index = pin_index(tiles, app)
    if index is None:
        return tiles
    previous = tiles[index]
    data = previous["tile-data"]
    if not refresh and tile_path(data) == app:
        return tiles
    updated = dict(data)
    # The bookmark can track a moved copy by file identity even when the URL changes.
    for field in ("book", "file-mod-date", "parent-mod-date"):
        updated.pop(field, None)
    updated["file-data"] = dict(data.get("file-data", {}), _CFURLString=app.as_uri() + "/", _CFURLStringType=15)
    updated["bundle-identifier"] = BUNDLE_ID
    tile = dict(previous, **{"tile-data": updated})
    if refresh and icon is not None:
        tile["GUID"] = icon_guid(tiles, index, icon)
    if tile == previous:
        return tiles
    result = list(tiles)
    result[index] = tile
    return result


def read_tiles():
    settings = plistlib.loads(subprocess.check_output([DEFAULTS, "export", DOMAIN, "-"]))
    return settings.get(KEY, [])


def write_tiles(tiles):
    xml = plistlib.dumps(tiles, sort_keys=False).decode()
    subprocess.run([DEFAULTS, "write", DOMAIN, KEY, xml], check=True)


def dock_pids():
    result = subprocess.run(
        ["/usr/bin/pgrep", "-u", str(os.getuid()), "-x", "Dock"], capture_output=True, text=True)
    if result.returncode not in (0, 1):
        raise RuntimeError("无法检查当前用户的程序坞进程。")
    return {int(line) for line in result.stdout.splitlines()}


def reload_dock():
    previous = dock_pids()
    if not previous:
        return False
    for pid in previous:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        current = dock_pids()
        if current and current.isdisjoint(previous):
            return True
        time.sleep(0.2)
    raise RuntimeError("已保存固定项，但未能确认程序坞重新载入。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--refresh", action="store_true", help="Clear cached metadata after replacing the bundle")
    parser.add_argument("--check", action="store_true", help="Verify the existing pin without changing preferences")
    args = parser.parse_args()
    app = args.app.expanduser().absolute()
    if app != Path.home() / "Applications/TeXeed.app":
        raise ValueError("程序坞只使用 ~/Applications/TeXeed.app，不指向构建或备份目录。")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != BUNDLE_ID or not (app / "Contents/Resources/TeXeed.icns").is_file():
        raise ValueError("安装路径中的应用不是预期的 TeXeed 或缺少图标。")

    original = read_tiles()
    index = pin_index(original, app)
    if index is None:
        print("程序坞未固定 TeXeed；未新建固定项。")
        return
    image = (app / "Contents/Resources/TeXeed.icns").read_bytes() if args.refresh and not args.check else None
    replacement = updated_tiles(original, app, args.refresh, icon=image)
    if args.check:
        if tile_path(original[index]["tile-data"]) != app:
            raise ValueError("程序坞中的 TeXeed 仍指向其他路径。")
    elif replacement is not original:
        if read_tiles() != original:
            raise RuntimeError("程序坞设置同时发生变化，未覆盖；请重试。")
        write_tiles(replacement)
        if read_tiles() != replacement:
            raise RuntimeError("未能确认写入后的程序坞固定项。")
        reload_dock()
    current = read_tiles()
    if pin_index(current, app) != index or tile_path(current[index]["tile-data"]) != app:
        raise RuntimeError("程序坞重新载入后没有保留 TeXeed 的目标或位置。")
    if image is not None and current[index].get("GUID") != replacement[index]["GUID"]:
        raise RuntimeError("程序坞重新载入后未保留 TeXeed 图标对应的固定项标识。")
    print(f"程序坞第 {index + 1} 项：{app}（{info['CFBundleShortVersionString']}，构建 {info['CFBundleVersion']}）")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(error, file=sys.stderr)
        raise SystemExit(1)
