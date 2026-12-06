#!/usr/bin/env python3
"""Exercise the native full-screen menu event route in a private offscreen window."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


def main():
    here = Path(__file__).resolve().parent
    repo = here.parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="23dedca", help="Source commit for the comparison build")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument("--reuse-binaries", action="store_true")
    parser.add_argument("--verify-settings", action="store_true", help="Run the isolated production settings sheet")
    args = parser.parse_args()
    sources = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if args.verify_settings:
        verify_settings(repo / sources, here, output)
        return
    variants = ["baseline", "candidate"]
    if not args.reuse_binaries:
        with tempfile.TemporaryDirectory(prefix="texeed-fullscreen-menu-") as scratch:
            files = ("TeXeedWindow.swift", "FullscreenMenu.swift", "CaptionWindowMenu.swift", "ProjectWindowPlacement.swift")
            baseline_has_menu = subprocess.run(
                ["git", "cat-file", "-e", f"{args.baseline}:{sources / 'FullscreenMenu.swift'}"],
                cwd=repo, capture_output=True).returncode == 0
            baseline = []
            for name in files if baseline_has_menu else files[:1]:
                destination = Path(scratch) / name
                destination.write_bytes(subprocess.check_output(
                    ["git", "show", f"{args.baseline}:{sources / name}"], cwd=repo))
                baseline.append(destination)
            inputs = {
                "baseline": [*(["-D", "HAS_MENU"] if baseline_has_menu else []), *baseline],
                "candidate": ["-D", "HAS_MENU", "-D", "CANDIDATE", *(repo / sources / name for name in files)],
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
            result = subprocess.run([output / variant], capture_output=True, text=True, timeout=20)
            (output / f"{index:02d}-{variant}.log").write_text(result.stdout + result.stderr)
            print(f"{index:02d} {variant} exit {result.returncode}", flush=True)
            if result.returncode != 0:
                raise RuntimeError(result.stdout + result.stderr)
            row[variant] = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        samples.append(row)
    (output / "samples.json").write_text(json.dumps(samples, indent=2) + "\n")


def verify_settings(sources, here, output):
    with tempfile.TemporaryDirectory(prefix="texeed-fullscreen-settings-") as scratch:
        temp = Path(scratch)
        # Configure the actual production menu without starting or activating the application.
        delegate = temp / "AppDelegate.swift"
        code = (sources / delegate.name).read_text()
        start = code.index("@main struct TeXeedMain")
        end = code.index("@MainActor final class AppDelegate")
        delegate.write_text(code[:start] + code[end:] +
                            "\nextension AppDelegate { func installFullscreenFixtureMenu() { configureMenu() } }\n")
        inputs = sorted(path for path in sources.glob("*.swift") if path.name != delegate.name)
        binary = temp / "settings"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-D", "SETTINGS", *inputs,
                        delegate, here / "Probe.swift", "-o", binary], check=True)
        environment = dict(os.environ, CFFIXED_USER_HOME=scratch, TEXEED_HOME=str(temp / "core"))
        result = subprocess.run([binary], capture_output=True, text=True, timeout=20, env=environment)
        (output / "settings.log").write_text(result.stdout + result.stderr)
        print(result.stdout + result.stderr, end="")
        result.check_returncode()


if __name__ == "__main__":
    main()
