#!/usr/bin/env python3
"""Replay TeXeed's screen-size tab placement against isolated projects."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sys
import argparse
import json
import os
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(source, out, baseline):
    clone = out / "sources"
    shutil.copytree(source, clone)
    delegate = clone / "AppDelegate.swift"
    source = delegate.read_text()
    source = source.replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
    source = source.replace("        NSApp.activate(ignoringOtherApps: true)\n", "", 1)
    delegate.write_text(source)
    result = out / "probe"
    flags = ["-D", "PREVIOUS_LAYOUT"] if baseline else []
    subprocess.run(
        ["xcrun", "swiftc", "-O", "-j", "6", "-swift-version", "5", "-parse-as-library", *flags,
         "-module-cache-path", out / "modules", *sorted(clone.glob("*.swift")), HERE / "NativeProbe.swift",
         "-o", result], check=True,
    )
    return result


def fixture(root, bridge):
    project = root / "CompactProject"
    project.mkdir(parents=True)
    (project / "main.tex").write_text(
        "\\documentclass{article}\n\\begin{document}\nCompact display and workspace test.\n\\input{child}\n\\end{document}\n"
    )
    (project / "child.tex").write_text("\\section{Child}\nFirst child line.\nSecond child line.\n")
    home = root / "home"
    home.mkdir()
    return project, dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(root / "core"),
                         TEXEED_MAC_BRIDGE=str(bridge.resolve()))


def capture(binary, root, name, project, environment, args):
    response = subprocess.run([binary, "--probe", project, *args], env=environment,
                              capture_output=True, text=True, timeout=25)
    (root / (name + ".log")).write_text(response.stdout + response.stderr)
    if response.returncode != 0:
        raise RuntimeError(response.stdout + response.stderr)
    return response.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--before")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--existing", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--conversation", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="grid-", dir=args.output.resolve()))
    print("Evidence:", work, flush=True)
    snapshots = {"candidate": ROOT / SOURCES}
    if args.before:
        snapshots["baseline"] = ROOT / SOURCES
        if not args.existing:
            old = work / "snapshot"
            old.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.before, str(SOURCES)), cwd=ROOT)
            subprocess.run(["tar", "-xf", "-", "-C", old], input=archive, check=True)
            snapshots["baseline"] = old / SOURCES
    if args.existing:
        binaries = {name: args.existing.resolve() / name / "probe" for name in snapshots}
    else:
        with ThreadPoolExecutor(max_workers=len(snapshots)) as pool:
            jobs = {name: pool.submit(build, source, work / name, name == "baseline" and not args.conversation) for name, source in snapshots.items()}
            binaries = {name: task.result() for name, task in jobs.items()}
    if args.build_only:
        return
    if args.conversation:
        case = work / "conversation"
        project, environment = fixture(case, args.bridge)
        print(capture(binaries["candidate"], case, "open", project, environment, ["--large", "--conversation"]), end="")
        if not args.before:
            return
    if not args.before:
        for name, arguments in [("compact", []), ("large", ["--large"])]:
            case = work / name
            project, environment = fixture(case, args.bridge)
            print(capture(binaries["candidate"], case, "open", project, environment, arguments), end="")
            if not arguments:
                print(capture(binaries["candidate"], case, "reopen", project, environment, ["--reopen"]), end="")
        return
    results = []
    for index in range(args.pairs + 1):
        order = list(binaries) if index % 2 else list(reversed(binaries))
        samples = {}
        for name in order:
            case = work / f"{index:02d}-{name}"
            project, environment = fixture(case, args.bridge)
            samples[name] = json.loads(capture(binaries[name], case, "layout", project, environment, ["--measure", "--large", "--conversation"] if args.conversation else ["--measure"]))
        results.append(samples)
        print(f"PASS native grid layout, pair {index}", flush=True)
    (work / "appkit.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
