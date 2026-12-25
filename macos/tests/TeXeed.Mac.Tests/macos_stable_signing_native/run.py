#!/usr/bin/env python3
"""Prove that an isolated Keychain item is readable by the next signed build only."""
import json
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from macos_signing import (  # noqa: E402
    CODESIGN, IDENTIFIER, SECURITY, SERVICE, SigningError, command, default_keychain,
    designated_requirement, initialize, requirement, sign_bundle, unlock_account, verify_official,
)

PROBE = r"""
import Foundation
import Security
var keychain: SecKeychain?
precondition(SecKeychainOpen(CommandLine.arguments[2], &keychain) == errSecSuccess)
let database = keychain!
SecKeychainSetUserInteractionAllowed(false)
let dummy = Data("fixture-only-not-a-real-credential".utf8)
var query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "org.texeed.tests.stable-signing",
    kSecAttrAccount as String: "isolated-fixture"
]
if CommandLine.arguments[1] == "add" {
    query[kSecUseKeychain as String] = database
    query[kSecValueData as String] = dummy
    let status = SecItemAdd(query as CFDictionary, nil)
    print(status)
    exit(status == errSecSuccess ? 0 : 1)
}
query[kSecMatchSearchList as String] = [database]
query[kSecMatchLimit as String] = kSecMatchLimitOne
query[kSecReturnData as String] = true
var entry: CFTypeRef?
let status = SecItemCopyMatching(query as CFDictionary, &entry)
print(status)
exit(status == errSecSuccess && entry as? Data == dummy ? 0 : 1)
"""


def isolated_bundle(path, source, build):
    contents = path / "Contents"
    mac = contents / "MacOS"
    runtime = contents / "Resources/Runtime"
    mac.mkdir(parents=True)
    runtime.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": IDENTIFIER, "CFBundleExecutable": "TeXeedMac",
        "CFBundleIconFile": "TeXeed.icns", "CFBundleShortVersionString": "0.0.0",
        "CFBundleVersion": str(build), "CFBundlePackageType": "APPL",
    }))
    source.write_text(PROBE.replace("var keychain: SecKeychain?",
                                    f'if CommandLine.arguments[1] == "version" {{ print({build}); exit(0) }}\n'
                                    "var keychain: SecKeychain?"), encoding="UTF-8")
    binary = mac / "TeXeedMac"
    command(["swiftc", source, "-o", binary], stderr=subprocess.DEVNULL)
    for name in ("libpdfium.dylib", "TeXeed.Mac.MarkdownEdit.dylib", "TeXeed.Mac.Bridge"):
        shutil.copy2(binary, runtime / name)
    return binary


def code_hash(bundle):
    output = command([CODESIGN, "-d", "--verbose=4", bundle], capture_output=True, text=True).stderr
    return next(line for line in output.splitlines() if line.startswith("CDHash="))


def keychain_search():
    return command([SECURITY, "list-keychains", "-d", "user"], text=True, stdout=subprocess.PIPE).stdout


def main():
    previous_search = keychain_search()
    with tempfile.TemporaryDirectory(prefix="texeed-stable-signing-") as tmp:
        root = Path(tmp)
        state = root / "signing"
        test_vault = root / "test-items.keychain-db"
        user_keychain = default_keychain()
        password = secrets.token_hex(32)
        try:
            initialize(state)
            pin = json.loads((state / "identity.json").read_text())["leafSHA1"]
            first_app = root / "v1" / "TeXeed.app"
            second_app = root / "v2" / "TeXeed.app"
            ad_hoc_app = root / "other" / "TeXeed.app"
            source = root / "Probe.swift"
            first = isolated_bundle(first_app, source, 1)
            second = isolated_bundle(second_app, source, 2)
            other = isolated_bundle(ad_hoc_app, source, 3)
            sign_bundle(first_app, state)
            sign_bundle(second_app, state)
            sign_bundle(ad_hoc_app, root / "never-initialized")
            assert code_hash(first_app) != code_hash(second_app)
            assert designated_requirement(first_app) == designated_requirement(second_app) == requirement(pin)
            verify_official(second_app, previous=first_app, directory=state)
            for directory in (state, root / "never-initialized"):
                try:
                    verify_official(ad_hoc_app, previous=second_app, directory=directory)
                    raise AssertionError("a temporary signing identity was accepted for a stable installation")
                except SigningError:
                    pass
            command([SECURITY, "create-keychain", "-p", password, test_vault])
            command([SECURITY, "unlock-keychain", "-p", password, test_vault])
            command([first, "add", test_vault])
            read = command([second, "read", test_vault], text=True, stdout=subprocess.PIPE)
            denied = subprocess.run([other, "read", test_vault], check=False, text=True, stdout=subprocess.PIPE)
            assert read.stdout.strip() == "0" and denied.returncode != 0 and denied.stdout.strip() == "-25293"
            print("PASS different builds, one strong designated requirement, no-interaction read; ad hoc denied")
            initialize(state)
            assert json.loads((state / "identity.json").read_text())["leafSHA1"] == pin
        finally:
            for vault in (test_vault, state / "identity.keychain-db"):
                if vault.exists():
                    subprocess.run([SECURITY, "delete-keychain", vault], check=False)
            subprocess.run([SECURITY, "delete-generic-password", "-a", unlock_account(state), "-s", SERVICE,
                            user_keychain], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    assert keychain_search() == previous_search
    print("PASS private setup and cleanup left the user's Keychain search list unchanged")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{Path(error.cmd[0]).name} failed: {error.returncode}")
