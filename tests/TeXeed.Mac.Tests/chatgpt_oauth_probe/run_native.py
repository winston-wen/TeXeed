"""Exercise Mac AI Settings and its actual OAuth bridge without opening a real browser."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path,
                        default=ROOT / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="texeed-native-oauth-") as temporary:
        workspace = Path(temporary)
        swift = workspace / "source"
        swift.mkdir()
        for file in (ROOT / "src/TeXeed.Mac/Sources/TeXeedMac").glob("*.swift"):
            if file.name != "AppDelegate.swift":
                shutil.copy2(file, swift / file.name)
        binary = workspace / "probe"
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *sorted(swift.glob("*.swift")),
                        SOURCE / "NativeOAuth.swift", "-o", binary], check=True)
        env = dict(os.environ, TEXEED_HOME=str(workspace / "ai-home"), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        result = subprocess.run([binary], env=env, timeout=45, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        print(result.stdout, end="")
        if result.returncode != 0 or "PASS completed native OAuth probe" not in result.stdout:
            raise SystemExit(result.returncode or 1)


if __name__ == "__main__":
    main()
