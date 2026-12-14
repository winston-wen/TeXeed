"""Draw actual AppKit emoji into PDF using only the release font resources."""

import argparse
from pathlib import Path
import plistlib
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = ROOT / "src/TeXeed.Mac/Sources/TeXeedMac"
FACES = ROOT / "prototypes/ai-chat-v02/fonts"


def files_at(destination, fallback=False):
    fonts = destination / "Fonts"
    emoji = destination / "Emoji"
    fonts.mkdir(parents=True)
    emoji.mkdir()
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Emoji/index.json", emoji)
    for name in ("TeXeedTwemojiVector.ttf", "Noto-COLRv1.ttf", "TeXeedEmojiPreview.ttf"):
        if fallback and name == "Noto-COLRv1.ttf":
            continue
        shutil.copy2(FACES / name, fonts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos/reading-emoji-native")
    args = parser.parse_args()
    binary = args.output / "probe"
    binary.parent.mkdir(parents=True, exist_ok=True)
    # The reader now shares font fallback with branch navigation. Include the
    # production typography declarations without linking the workspace controls.
    typography = args.output / "NavigationTypography.swift"
    definitions, marker, _ = (SOURCE / "AIBranchNavigationBar.swift").read_text().partition("@MainActor class AIBranchNavigationButton:")
    assert marker and "enum AIBranchNavigationTypography" in definitions
    typography.write_text(definitions)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-O", typography, SOURCE / "AIReadingEmoji.swift",
                    SOURCE / "AIReadingTypography.swift", HERE / "Probe.swift", "-o", binary], check=True)
    for fallback in (False, True):
        name = "Fallback" if fallback else "Primary"
        contents = args.output / f"{name}.app" / "Contents"
        launch = contents / "MacOS" / "probe"
        launch.parent.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": f"org.texeed.ReadingEmojiProbe.{name}",
            "CFBundleExecutable": "probe", "CFBundlePackageType": "APPL"
        }))
        files_at(contents / "Resources/Assets", fallback)
        shutil.copy2(binary, launch)
        args_list = [launch.resolve(), args.output.resolve()]
        if fallback:
            args_list.append("--twemoji")
        subprocess.run(args_list, check=True, timeout=30)


if __name__ == "__main__":
    main()
