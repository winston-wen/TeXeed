#!/usr/bin/env python3
"""Replay native secondary-click behavior on clipped workspace titles."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]


def compile_probe(sources, executable, optimized=False):
    swift = [path for path in sorted(sources.glob("*.swift")) if path.name != "AppDelegate.swift"]
    flags = ["-D", "RAIL_ESCAPE"] if "var onCancelPointerGesture" in (sources / "TeXeedWindow.swift").read_text() else []
    if optimized:
        flags.extend(["-O", "-j", "4"])
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *flags, *swift, HERE / "Probe.swift",
                    "-o", executable], check=True, timeout=180)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before-sources", type=Path)
    parser.add_argument("--sources", type=Path, default=REPO / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/macos-sidebar-context")
    parser.add_argument("--samples", type=int, default=1)
    parser.add_argument("--project-files", action="store_true", help="Exercise the project file tree's native menus")
    parser.add_argument("--keyboard-files", action="store_true", help="Exercise Shift+F10 with the native project tree focused")
    parser.add_argument("--measure-keyboard-files", action="store_true", help="Measure the first pointer and keyboard project file menus")
    parser.add_argument("--reuse-probes", type=Path, help="Reuse previously compiled before and candidate probes")
    parser.add_argument("--rail-order", action="store_true", help="Drag icons through the rail and its empty space")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="check-"))
    print(f"Evidence: {run}", flush=True)
    probes = args.reuse_probes.resolve() if args.reuse_probes else run
    variants = []
    keyboard = args.keyboard_files or args.measure_keyboard_files
    if args.before_sources or (args.reuse_probes and (probes / "before").exists()):
        previous = probes / "before"
        if not args.reuse_probes:
            compile_probe(args.before_sources, previous, optimized=keyboard)
        variants.append((previous, ["--before"]))
    candidate = probes / "candidate"
    if not args.reuse_probes:
        compile_probe(args.sources, candidate, optimized=keyboard)
    variants.append((candidate, []))

    results = {"before": [], "candidate": []}
    extra = [flag for flag, enabled in [("--project-files", args.project_files), ("--rail-order", args.rail_order),
             ("--keyboard-files", keyboard), ("--measure-keyboard-files", args.measure_keyboard_files)] if enabled]

    def capture(binary, flags, name):
        result = subprocess.run([binary, *flags, *extra], capture_output=True, text=True, timeout=20)
        (run / f"{binary.name}-{name}.log").write_text(result.stdout + result.stderr)
        if result.returncode:
            print(result.stderr, end="")
            result.check_returncode()
        return json.loads(result.stdout)

    if args.measure_keyboard_files:
        for binary, flags in variants:
            capture(binary, flags, "warmup")
    for index in range(args.samples):
        for binary, flags in (variants if index % 2 == 0 else reversed(variants)):
            results[binary.name].append(capture(binary, flags, index + 1))
    (run / "native.json").write_text(json.dumps(results, indent=2) + "\n")
    if args.rail_order:
        print("PASS native sidebar rail reorder and cancel")
    elif keyboard:
        print("PASS keyboard project-file menu, cancel focus and pointer controls")
    elif args.project_files:
        print("PASS native project-file menus")
    else:
        print("PASS native sidebar title hold, clip, release and selection")


if __name__ == "__main__":
    main()
