#!/usr/bin/env python3
"""Replay the former in-window macOS full-screen overlay in an offscreen window."""

import argparse
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


def main():
    here = Path(__file__).resolve().parent
    repo = here.parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Source commit for the comparison build")
    parser.add_argument("--overlay-revision", default="9be7bb53",
                        help="Older revision still using the overlay. For the current menu use fullscreen_system_menu_native.")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument("--reuse-binaries", action="store_true")
    parser.add_argument("--verify-settings", action="store_true", help="Run the isolated production settings sheet")
    parser.add_argument("--arrow-navigation", action="store_true", help="Compare menu arrow navigation in builds with the menu")
    parser.add_argument("--disabled-submenus", action="store_true", help="Compare navigation in a group of disabled commands")
    parser.add_argument("--navigation-ends", action="store_true", help="Check Home and End for headings and menu commands")
    parser.add_argument("--bridge", type=Path, help="Built bridge for the production project fixture")
    args = parser.parse_args()
    previous = "6b55965" if args.navigation_ends else "0d2724b" if args.disabled_submenus else "23dedca"
    baseline_revision = args.baseline or previous
    verify_arrows = args.arrow_navigation or args.disabled_submenus
    sources = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if args.verify_settings:
        if verify_arrows and (args.bridge is None or not args.bridge.is_file()):
            parser.error("The production arrow fixture requires --bridge")
        with tempfile.TemporaryDirectory(prefix="texeed-fullscreen-legacy-sources-") as work:
            archived = subprocess.check_output(mac_history.archive(args.overlay_revision, str(sources)), cwd=repo)
            subprocess.run(["tar", "-xf", "-", "-C", work], input=archived, check=True)
            verify_settings(Path(work) / sources, here, output, args.bridge if verify_arrows else None)
        return
    variants = ["baseline", "candidate"]
    if not args.reuse_binaries:
        with tempfile.TemporaryDirectory(prefix="texeed-fullscreen-menu-") as scratch:
            files = ("TeXeedWindow.swift", "FullscreenMenu.swift", "CaptionWindowMenu.swift", "ProjectWindowPlacement.swift")
            baseline_has_menu = subprocess.run(
                ["git", "cat-file", "-e", mac_history.source(f"{baseline_revision}:{sources / 'FullscreenMenu.swift'}")],
                cwd=repo, capture_output=True).returncode == 0
            baseline = []
            for name in files if baseline_has_menu else files[:1]:
                destination = Path(scratch) / ("before-" + name)
                destination.write_bytes(subprocess.check_output(
                    ["git", "show", mac_history.source(f"{baseline_revision}:{sources / name}")], cwd=repo))
                baseline.append(destination)
            candidate = []
            for name in files:
                destination = Path(scratch) / name
                destination.write_bytes(subprocess.check_output(
                    ["git", "show", mac_history.source(f"{args.overlay_revision}:{sources / name}")], cwd=repo))
                candidate.append(destination)
            inputs = {
                "baseline": [*(["-D", "HAS_MENU"] if baseline_has_menu else []), *baseline],
                "candidate": ["-D", "HAS_MENU", "-D", "CANDIDATE", *candidate],
            }
            for variant, arguments in inputs.items():
                subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-parse-as-library", *arguments,
                                here / "Probe.swift", "-o", output / variant], check=True)
    if args.compile_only:
        return
    samples = []
    for index in range(args.pairs + 1):
        order = variants if index % 2 == 0 else list(reversed(variants))
        row = {"pair": index, "warmup": index == 0}
        for variant in order:
            environment = dict(os.environ)
            if verify_arrows:
                environment["TEXEED_FULLSCREEN_ARROWS"] = "arrows-only" if args.disabled_submenus and variant == "baseline" else variant
            if args.navigation_ends:
                environment["TEXEED_FULLSCREEN_ENDS"] = variant
            result = subprocess.run([output / variant], capture_output=True, text=True, timeout=20, env=environment)
            (output / f"{index:02d}-{variant}.log").write_text(result.stdout + result.stderr)
            print(f"{index:02d} {variant} exit {result.returncode}", flush=True)
            if result.returncode != 0:
                raise RuntimeError(result.stdout + result.stderr)
            row[variant] = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        samples.append(row)
    (output / "samples.json").write_text(json.dumps(samples, indent=2) + "\n")


def verify_settings(sources, here, output, bridge):
    with tempfile.TemporaryDirectory(prefix="texeed-fullscreen-settings-") as scratch:
        temp = Path(scratch)
        # Configure the actual production menu without starting or activating the application.
        delegate = temp / "AppDelegate.swift"
        code = (sources / delegate.name).read_text()
        start = code.index("@main struct TeXeedMain")
        end = code.index("@MainActor final class AppDelegate")
        delegate.write_text(code[:start] + code[end:] +
                            "\nextension AppDelegate { func installFullscreenFixtureMenu() { configureMenu() } }\n" +
                            """\nextension AppDelegate {
    func openFullscreenTestProject(_ path: String) {
        state.livePreview = false
        application(NSApp, open: [URL(fileURLWithPath: path)])
        recents = [path]
        saveRecents()
    }
    var fullscreenTestProjectReady: Bool { state.entry != nil && !state.opening }
}\n""")
        inputs = sorted(path for path in sources.glob("*.swift") if path.name != delegate.name)
        binary = temp / "settings"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-D", "SETTINGS", *inputs,
                        delegate, here / "Probe.swift", "-o", binary], check=True)
        environment = dict(os.environ, CFFIXED_USER_HOME=scratch, TEXEED_HOME=str(temp / "core"))
        if bridge is not None:
            fixture = temp / "ResearchNote" / "main.tex"
            fixture.parent.mkdir()
            fixture.write_text("\\documentclass{article}\n\\begin{document}Test\\end{document}\n")
            environment["TEXEED_FULLSCREEN_PRODUCTION_RECENT"] = str(fixture)
            environment["TEXEED_MAC_BRIDGE"] = str(bridge.resolve())
        result = subprocess.run([binary], capture_output=True, text=True, timeout=20, env=environment)
        (output / "settings.log").write_text(result.stdout + result.stderr)
        print(result.stdout + result.stderr, end="")
        result.check_returncode()


if __name__ == "__main__":
    main()
