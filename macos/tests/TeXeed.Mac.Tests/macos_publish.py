"""Verify macOS release installation in a temporary directory without touching the Dock."""

import argparse
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tempfile
import time


REPO = Path(__file__).resolve().parents[2]
PUBLISH = REPO / "scripts/publish-macos.sh"
sys.path.insert(0, str(PUBLISH.parent))


def fixture(bundle, info, marker):
    mac = bundle / "Contents/MacOS"
    resources = bundle / "Contents/Resources"
    mac.mkdir(parents=True)
    resources.mkdir()
    shutil.copy("/bin/sleep", mac / "TeXeedMac")
    (resources / "TeXeed.icns").write_bytes(marker)
    with (bundle / "Contents/Info.plist").open("wb") as stream:
        plistlib.dump(info, stream)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", bundle], check=True, capture_output=True)


def verify(directory, built_app):
    installation = directory / "temporary Applications"
    installation.mkdir()
    previous = installation / "TeXeed.app"
    fresh = directory / "fresh installation"
    candidate = directory / "candidate.app"
    invalid = directory / "old-version.app"
    unexpected = directory / "incorrect-identity.app"
    with (REPO / "src/TeXeed.Mac/Info.plist").open("rb") as stream:
        source = plistlib.load(stream)
    fixture(previous, {**source, "CFBundleVersion": "1"}, b"old")
    fixture(invalid, {**source, "CFBundleVersion": "2"}, b"stale")
    fixture(unexpected, {**source, "CFBundleIdentifier": "example.not-texeed"}, b"wrong")
    fixture(candidate, source, b"current")
    icon = "Contents/Resources/TeXeed.icns"

    def publish(path=candidate, to=installation, fails=None):
        command = [PUBLISH, "--app", path, "--install-dir", to]
        if not to.exists():
            to.mkdir()
        result = subprocess.run(command, cwd=directory, capture_output=True, text=True)
        if fails:
            assert result.returncode != 0 and fails in result.stderr, (result.stdout, result.stderr)
        else:
            assert result.returncode == 0, (result.stdout, result.stderr)
        return result

    publish(invalid, fails="当前源码不一致")
    publish(unexpected, fails="应用标识")
    assert (previous / icon).read_bytes() == b"old"
    with subprocess.Popen([previous / "Contents/MacOS/TeXeedMac", "30"]) as running:
        try:
            time.sleep(.15)
            publish(fails="正在从此入口运行")
            assert running.poll() is None and (previous / icon).read_bytes() == b"old"
        finally:
            running.terminate()
            running.wait(timeout=5)
    publish()
    assert (previous / icon).read_bytes() == b"current"
    backups = list((installation / ".texeed-rollbacks").glob("*/TeXeed.app"))
    assert len(backups) == 1 and (backups[0] / icon).read_bytes() == b"old"
    publish()
    assert len(list((installation / ".texeed-rollbacks").glob("*/TeXeed.app"))) == 1
    publish(to=fresh)
    assert (fresh / "TeXeed.app" / icon).read_bytes() == b"current"
    assert not (fresh / ".texeed-rollbacks").exists()
    assert not list(installation.glob(".texeed-publish-*"))

    failed_installation = directory / "post-install verification failure"
    failed_target = failed_installation / "TeXeed.app"
    fixture(failed_target, {**source, "CFBundleVersion": "3"}, b"restore me")
    publisher = runpy.run_path(str(REPO / "scripts/publish-macos.py"))
    install = publisher["install"]
    real_verify = publisher["verify"]
    error_type = publisher["PublishError"]
    expected = real_verify(candidate)

    def fail_after_swap(bundle):
        verified = real_verify(bundle)
        if bundle == failed_target and verified == expected:
            raise error_type("the post-install verification failed")
        return verified

    install.__globals__["verify"] = fail_after_swap
    try:
        install(candidate, failed_target, failed_installation / ".texeed-rollbacks", expected, register=False)
    except error_type as error:
        assert str(error) == "the post-install verification failed"
    else:
        raise AssertionError("The post-install failure did not propagate")
    finally:
        install.__globals__["verify"] = real_verify
    assert (failed_target / icon).read_bytes() == b"restore me"
    assert not list(failed_installation.glob(".texeed-publish-*"))

    aliased = directory / "aliased installation"
    aliased.mkdir()
    (aliased / "TeXeed.app").symlink_to(previous)
    publish(to=aliased, fails="应用符号链接")
    assert (aliased / "TeXeed.app").is_symlink()
    if built_app:
        actual = directory / "built release"
        publish(path=built_app, to=actual)
        for name in ("Contents/Info.plist", icon):
            assert (actual / "TeXeed.app" / name).read_bytes() == (built_app / name).read_bytes()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--built-app", type=Path, help="Also verify an actual signed build in isolation")
    args = parser.parse_args()
    built_app = args.built_app.resolve(strict=True) if args.built_app else None
    with tempfile.TemporaryDirectory(prefix="texeed-publish-test-") as folder:
        verify(Path(folder).resolve(), built_app)
    print("PASS signed bundle, version/identity rejection, running process, atomic replacement, rollback and idempotence")
