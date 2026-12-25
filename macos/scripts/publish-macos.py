"""Install a signed TeXeed release and update its existing Dock entry."""

import argparse
import ctypes
import fcntl
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

from macos_signing import SigningError, verify_official


REPO = Path(__file__).resolve().parent.parent
IDENTIFIER = "TeXeed.Desktop"
EXECUTABLE = "TeXeedMac"
ICON = "TeXeed.icns"
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/"
              "LaunchServices.framework/Support/lsregister")
AT_FDCWD = -2
RENAME_SWAP = 0x2
RENAME_EXCL = 0x4


class PublishError(Exception):
    pass


def run(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def identity(bundle):
    if bundle.is_symlink() or not bundle.is_dir():
        raise PublishError(f"不是可安装的普通应用包：{bundle}")
    info = plist(bundle / "Contents/Info.plist")
    if (info.get("CFBundleIdentifier"), info.get("CFBundleExecutable"), info.get("CFBundleIconFile")) != (
        IDENTIFIER, EXECUTABLE, ICON
    ):
        raise PublishError(f"应用标识、程序名或图标不符，未安装：{bundle}")
    version, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    if any(not isinstance(value, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", value)
           for value in (version, build)):
        raise PublishError(f"应用版本号或构建号无效：{bundle}")
    if (not os.access(bundle / "Contents/MacOS" / EXECUTABLE, os.X_OK)
            or not (bundle / "Contents/Resources" / ICON).is_file()):
        raise PublishError(f"应用程序或图标缺失：{bundle}")
    return version, build


def verify(bundle):
    version = identity(bundle)
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle])
    signature = run(["/usr/bin/codesign", "-d", "--verbose=4", bundle],
                    capture_output=True, text=True).stderr
    hashes = re.findall(r"^CDHash=([0-9a-f]+)$", signature, flags=re.MULTILINE)
    if f"Identifier={IDENTIFIER}" not in signature.splitlines() or len(hashes) != 1:
        raise PublishError(f"代码签名的应用身份不符：{bundle}")
    return version, hashes[0]


def ensure_closed(bundle):
    binary = str(bundle / "Contents/MacOS" / EXECUTABLE)
    # macOS ps returns the executable path, without its arguments, for comm.
    processes = run(["/bin/ps", "-axww", "-o", "comm="], capture_output=True, text=True).stdout
    if any(line.strip() == binary for line in processes.splitlines()):
        raise PublishError(f"TeXeed 正在从此入口运行，请正常退出后再发布：{bundle}")


def rename(source, target, flags):
    """Swap two app bundles on the same volume without a gap at the Dock path."""
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    call = libc.renameatx_np
    call.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    call.restype = ctypes.c_int
    if call(AT_FDCWD, os.fsencode(source), AT_FDCWD, os.fsencode(target), flags) != 0:
        error = ctypes.get_errno()
        raise OSError(error, f"无法原子替换 {target}：{os.strerror(error)}")


def save_previous(installed, archive, previous):
    (version, build), _ = previous
    archive.mkdir(parents=True, exist_ok=True)
    location = Path(tempfile.mkdtemp(prefix=f"{version}-b{build}-", dir=archive))
    backup = location / "TeXeed.app"
    try:
        run(["/usr/bin/ditto", installed, backup])
        if verify(backup) != previous:
            raise PublishError("旧版备份未通过签名比对，未替换。")
    except BaseException:
        shutil.rmtree(location)
        raise
    print(f"旧版已备份：{backup}", flush=True)


def install(candidate, installed, archive, expected, register):
    if installed.is_symlink():
        raise PublishError(f"不会覆盖应用符号链接：{installed}")
    had_previous = installed.exists()
    previous = verify(installed) if had_previous else None
    if previous == expected:
        if register:
            run([LSREGISTER, "-f", installed])
        return
    ensure_closed(installed)
    stage = Path(tempfile.mkdtemp(prefix=".texeed-publish-", dir=installed.parent))
    incoming = stage / "TeXeed.app"
    preserve_stage = False
    try:
        run(["/usr/bin/ditto", candidate, incoming])
        if verify(incoming) != expected:
            raise PublishError("暂存应用未通过签名比对，未替换。")
        if previous is not None:
            save_previous(installed, archive, previous)
        ensure_closed(installed)
        rename(incoming, installed, RENAME_SWAP if had_previous else RENAME_EXCL)
        try:
            if verify(installed) != expected:
                raise PublishError("安装后的应用未通过签名比对。")
            if register:
                run([LSREGISTER, "-f", installed])
        except BaseException:
            try:
                if had_previous:
                    rename(incoming, installed, RENAME_SWAP)
                else:
                    rename(installed, incoming, RENAME_EXCL)
            except OSError as error:
                preserve_stage = True
                raise PublishError(f"安装后检查失败且无法还原，已保留暂存位置 {stage}：{error}") from error
            raise
    finally:
        if not preserve_stage:
            shutil.rmtree(stage)


def main():
    parser = argparse.ArgumentParser(prog="publish-macos.sh", description="安装已签名的 TeXeed 并刷新原有程序坞入口。")
    parser.add_argument("--app", type=Path, help="安装已构建、已验证的应用；省略则从当前源码构建")
    parser.add_argument("--skip-dock", action="store_true", help="安装并注册应用，但不修改程序坞")
    parser.add_argument("--install-dir", type=Path, help="仅测试：安装到指定目录，不注册或修改程序坞")
    args = parser.parse_args()
    if sys.platform != "darwin":
        raise PublishError("此发布脚本仅在 macOS 运行。")

    production_dir = Path.home() / "Applications"
    isolated = args.install_dir is not None
    if isolated and args.install_dir.resolve() == production_dir.resolve():
        raise PublishError("测试安装目录不能是正式应用目录。")
    install_dir = args.install_dir.resolve() if isolated else production_dir
    if install_dir.is_symlink():
        raise PublishError(f"不会安装到符号链接目录：{install_dir}")
    archive = install_dir / ".texeed-rollbacks" if isolated else REPO / "artifacts/macos/rollbacks"
    candidate = args.app or REPO / "artifacts/macos/TeXeed.app"
    if args.app is None:
        run([REPO / "scripts/build-macos.sh"], cwd=REPO)
    expected = verify(candidate)
    version, build = expected[0]
    source = plist(REPO / "src/TeXeed.Mac/Info.plist")
    if expected[0] != (source["CFBundleShortVersionString"], source["CFBundleVersion"]):
        raise PublishError("应用包的版本或构建号与当前源码不一致，未安装。")

    install_dir.mkdir(parents=True, exist_ok=True)
    installed = install_dir / "TeXeed.app"
    lock_path = install_dir / ".texeed-publish.lock"
    # The persistent lock file avoids racing another publisher on a replacement inode.
    fd = os.open(lock_path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise PublishError("另一个 TeXeed 发布正在执行。") from error
        if not isolated:
            verify_official(candidate, previous=installed)
        install(candidate, installed, archive, expected, register=not isolated)
        print(f"已核对 macOS {version}（构建 {build}）：{installed}", flush=True)
        if not (args.skip_dock or isolated):
            updated = subprocess.run([sys.executable, REPO / "scripts/update-macos-dock.py", "--app", installed,
                                      "--refresh"])
            if updated.returncode != 0:
                raise PublishError("新版已安装，但未能更新程序坞。请修正程序坞问题后重新运行发布脚本。")


if __name__ == "__main__":
    try:
        main()
    except (PublishError, SigningError, OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
