"""Private, per-Mac TeXeed signing identity; no global certificate trust changes."""

import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import subprocess
import sys
import tempfile


IDENTIFIER = "TeXeed.Desktop"
SERVICE = "TeXeed.LocalSigning.Unlock"
SECURITY = "/usr/bin/security"
CODESIGN = "/usr/bin/codesign"
OPENSSL = "/usr/bin/openssl"
STATE_FILE = "identity.json"
VAULT_FILE = "identity.keychain-db"


class SigningError(Exception):
    pass


def state_dir():
    return Path.home() / "Library/Application Support/TeXeed/LocalSigning"


def command(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def default_keychain():
    output = command([SECURITY, "default-keychain", "-d", "user"],
                     text=True, stdout=subprocess.PIPE).stdout
    values = shlex.split(output)
    if len(values) != 1 or not Path(values[0]).is_file():
        raise SigningError("无法确定当前用户用于保存签名库解锁凭据的钥匙串。")
    return values[0]


def unlock_account(directory):
    key = hashlib.sha256(os.fsencode(directory.resolve())).hexdigest()
    return IDENTIFIER + "." + key


def checked_state(directory):
    if not directory.exists() and not directory.is_symlink():
        return None
    if directory.is_symlink() or not directory.is_dir():
        raise SigningError(f"固定签名目录无效：{directory}")
    stat = directory.stat()
    if stat.st_uid != os.getuid() or stat.st_mode & 0o077:
        raise SigningError(f"固定签名目录必须仅供当前用户使用：{directory}")
    paths = [directory / name for name in (STATE_FILE, VAULT_FILE)]
    if any(p.is_symlink() or not p.is_file() for p in paths):
        raise SigningError(f"固定签名状态不完整；未降级为临时签名：{directory}")
    state = json.loads(paths[0].read_text(encoding="UTF-8"))
    pin = state.get("leafSHA1")
    if (state.get("identifier") != IDENTIFIER or not isinstance(pin, str)
            or not re.fullmatch(r"[a-f0-9]{40}", pin)):
        raise SigningError("固定签名状态的应用标识或证书指纹无效。")
    keychain = state.get("unlockKeychain")
    if not isinstance(keychain, str) or not Path(keychain).is_file():
        raise SigningError("未找到原来的签名库解锁凭据所在钥匙串。")
    return (pin, keychain)


def requirement(pin):
    return f'identifier "{IDENTIFIER}" and certificate leaf = H"{pin}"'


def designated_requirement(app):
    result = command([CODESIGN, "-d", "-r-", app], capture_output=True, text=True)
    for line in (result.stdout + "\n" + result.stderr).splitlines():
        if line.startswith("# designated =>"):
            return line.partition("=>")[2].strip()
        if line.startswith("designated =>"):
            return line.partition("=>")[2].strip()
    raise SigningError(f"无法读取应用签名身份：{app}")


def verify_official(candidate, previous=None, directory=None):
    directory = directory if directory is not None else state_dir()
    state = checked_state(directory)
    actual = designated_requirement(candidate)
    if state is not None and actual != requirement(state[0]):
        raise SigningError("应用不是由本机已固定的 TeXeed 签名身份签署，未覆盖。")
    if previous is not None and previous.exists():
        old = designated_requirement(previous)
        if not old.startswith("cdhash ") and actual != old:
            raise SigningError("新版签名身份与已安装版本不同，未覆盖，以免重置钥匙串授权。")


def initialize(directory):
    if checked_state(directory) is not None:
        print("已存在固定的本机 TeXeed 签名身份，未更换。")
        return
    user_keychain = default_keychain()
    account = unlock_account(directory)
    password = secrets.token_hex(32)
    vault = directory / VAULT_FILE
    directory.parent.mkdir(parents=True, exist_ok=True)
    directory.mkdir(mode=0o700, exist_ok=False)
    created_secret = False
    try:
        with tempfile.TemporaryDirectory(prefix=".import-", dir=directory) as tmp:
            private = Path(tmp)
            key = private / "key.pem"
            certificate = private / "cert.pem"
            identity = private / "identity.p12"
            environment = dict(os.environ, TEXEED_SIGNING_IMPORT_PASSWORD=password)
            # This leaf is not a CA and is never trusted globally. Its exact
            # certificate stays pinned in the designated requirement.
            config = private / "openssl.cnf"
            config.write_text("""[req]
distinguished_name=dn
x509_extensions=extensions
prompt=no
[dn]
CN=TeXeed Local Code Signing
[extensions]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=codeSigning
""", encoding="UTF-8")
            env_password = "env:TEXEED_SIGNING_IMPORT_PASSWORD"
            command([OPENSSL, "req", "-new", "-newkey", "rsa:3072", "-x509", "-sha256", "-days", "7300",
                     "-config", config, "-passout", env_password, "-keyout", key, "-out", certificate],
                    env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            command([OPENSSL, "pkcs12", "-export", "-inkey", key, "-passin", env_password, "-in", certificate,
                     "-name", "TeXeed Local Code Signing", "-keypbe", "PBE-SHA1-3DES",
                     "-certpbe", "PBE-SHA1-3DES", "-macalg", "sha1", "-passout", env_password,
                     "-out", identity], env=environment)
            der = command([OPENSSL, "x509", "-in", certificate, "-outform", "DER"],
                          stdout=subprocess.PIPE).stdout
            pin = hashlib.sha1(der).hexdigest()
            command([SECURITY, "create-keychain", "-p", password, vault])
            command([SECURITY, "unlock-keychain", "-p", password, vault])
            command([SECURITY, "import", identity, "-k", vault, "-P", password, "-T", CODESIGN])
            command([SECURITY, "lock-keychain", vault])
        command([SECURITY, "add-generic-password", "-a", account, "-s", SERVICE, "-w", password,
                 "-T", SECURITY, user_keychain])
        created_secret = True
        (directory / STATE_FILE).write_text(json.dumps({
            "identifier": IDENTIFIER, "leafSHA1": pin, "unlockKeychain": user_keychain
        }, indent=2) + "\n", encoding="UTF-8")
    except BaseException:
        if created_secret:
            subprocess.run([SECURITY, "delete-generic-password", "-a", account, "-s", SERVICE, user_keychain],
                           check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if vault.exists():
            subprocess.run([SECURITY, "delete-keychain", vault], check=False,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        shutil.rmtree(directory)
        raise
    print("固定签名已配置。未更改系统信任，也未读取或删除任何 AI 连接凭据。")


def sign_bundle(bundle, directory):
    state = checked_state(directory)
    targets = list(bundle / "Contents/Resources/Runtime" / name for name in (
        "libpdfium.dylib", "TeXeed.Mac.MarkdownEdit.dylib", "TeXeed.Mac.Bridge"
    ))
    targets.append(bundle)
    if state is None:
        for path in targets:
            command([CODESIGN, "--force", "--sign", "-", path])
    else:
        pin, user_keychain = state
        vault = directory / VAULT_FILE
        lock = os.open(directory / "sign.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        with os.fdopen(lock, "rb") as stream:
            fcntl.flock(stream, fcntl.LOCK_EX)
            unlock = command([SECURITY, "find-generic-password", "-a", unlock_account(directory), "-s", SERVICE,
                              "-w", user_keychain], stdout=subprocess.PIPE, text=True).stdout.rstrip("\n")
            if not re.fullmatch(r"[a-f0-9]{64}", unlock):
                raise SigningError("本机签名库的解锁凭据格式无效。")
            command([SECURITY, "unlock-keychain", "-p", unlock, vault])
            try:
                for path in targets:
                    signing = [CODESIGN, "--force", "--keychain", vault, "--sign", pin]
                    if path == bundle:
                        signing.extend(["--requirements", "=designated => " + requirement(pin)])
                    command([*signing, path])
            finally:
                command([SECURITY, "lock-keychain", vault])
        verify_official(bundle, directory=directory)
    command([CODESIGN, "--verify", "--deep", "--strict", bundle])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("initialize", "sign"))
    parser.add_argument("bundle", nargs="?", type=Path)
    args = parser.parse_args()
    try:
        if args.action == "initialize" and args.bundle is None:
            initialize(state_dir())
        elif args.action == "sign" and args.bundle is not None:
            sign_bundle(args.bundle, state_dir())
        else:
            parser.error("sign 需要一个应用包路径，initialize 不带路径。")
    except (OSError, ValueError, SigningError, subprocess.CalledProcessError) as error:
        # Security commands can carry an unlock secret in their argument list.
        # Do not include those arguments in a build log.
        if isinstance(error, subprocess.CalledProcessError):
            message = f"{Path(error.cmd[0]).name} 退出码 {error.returncode}"
        else:
            message = str(error)
        print("TeXeed 签名失败：" + message, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
