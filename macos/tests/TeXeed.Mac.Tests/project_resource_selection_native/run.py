"""Compare the native project tree's treatment of referenced and unreferenced PDF files."""

import argparse
import base64
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import plistlib
import shutil
from statistics import median
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
OUTPUT = ROOT / "artifacts/macos-project-resource-selection"
PDF = (
    "JVBERi0xLjQKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUgL1Bh"
    "Z2VzIC9LaWRzIFszIDAgUl0gL0NvdW50IDEgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVk"
    "aWFCb3ggWzAgMCAzMiAzMl0gL1Jlc291cmNlcyA8PD4+IC9Db250ZW50cyA0IDAgUiA+PgplbmRvYmoKNCAwIG9iago8PCAvTGVu"
    "Z3RoIDE1ID4+CnN0cmVhbQowIDAgMTIgMTIgcmUgZgplbmRzdHJlYW0KZW5kb2JqCnhyZWYKMCA1CjAwMDAwMDAwMDAgNjU1MzUg"
    "ZiAKMDAwMDAwMDAwOSAwMDAwMCBuIAowMDAwMDAwMDU4IDAwMDAwIG4gCjAwMDAwMDAxMTUgMDAwMDAgbiAKMDAwMDAwMDIxNiAw"
    "MDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDUgL1Jvb3QgMSAwIFIgPj4Kc3RhcnR4cmVmCjI4MAolJUVPRgo="
)
SOURCE = (
    b"\\documentclass{article}\n\\usepackage{graphicx}\n\\begin{document}\n"
    b"Resource routing audit.\n\\includegraphics{figure.pdf}\n\\end{document}\n"
)


def fixture(directory):
    project = directory / "project"
    project.mkdir()
    files = {"main.tex": SOURCE, "note.txt": b"LOCAL-RESOURCE-AUDIT\n",
             "figure.pdf": base64.b64decode(PDF), "loose.pdf": base64.b64decode(PDF)}
    hashes = {name: sha256(content).hexdigest() for name, content in files.items()}
    assert hashes["main.tex"] == "07fd6b98371a961c7426afd44fb3c18faad2cdf6c9835666c989dd8666d93a12"
    assert hashes["figure.pdf"] == "ff6b3a0595fd0489032e3a0fb7d418b45c0ee55105d02104793ce8afd3ed92f7"
    for name, content in files.items():
        (project / name).write_bytes(content)
    return project / "main.tex", hashes


def build(directory, revision):
    relative = "src/TeXeed.Mac/Sources/TeXeedMac"
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, relative), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", directory], input=archive, check=True)
    else:
        shutil.copytree(ROOT / relative, directory / relative)
    sources = directory / relative
    delegate = sources / "AppDelegate.swift"
    code = delegate.read_text()
    code = code.replace("@main struct TeXeedMain", "struct TeXeedMain", 1)
    code = code.replace("        NSApp.activate(ignoringOtherApps: true)\n", "")
    code = code.replace('        window.setFrameAutosaveName("TeXeed Main")\n', "")
    alert = "    private func present(_ error: Error) {\n        let alert = NSAlert(error: error)\n        alert.beginSheetModal(for: window)\n    }"
    assert code.count(alert) == 1
    code = code.replace(alert, "    private func present(_ error: Error) { ResourceSelectionTrace.errors.append(error.localizedDescription) }")
    delegate.write_text(code + "\nextension AppDelegate { var resourceProbeState: Workspace { state } }\n")
    workspace = sources / "Workspace.swift"
    code = workspace.read_text()
    launch = "NSWorkspace.shared.open(URL(fileURLWithPath: path))"
    assert code.count(launch) <= 1
    workspace.write_text(code.replace(launch, "ResourceSelectionTrace.launches.append(path)"))
    bundle = directory / "ResourceSelectionProbe.app"
    executable = bundle / "Contents/MacOS/ResourceSelectionProbe"
    executable.parent.mkdir(parents=True)
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.ResourceSelectionProbe",
        "CFBundleExecutable": "ResourceSelectionProbe", "CFBundlePackageType": "APPL",
    }))
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j", "4",
                    *map(str, sorted(sources.glob("*.swift"))), HERE / "Probe.swift", "-o", executable],
                   check=True, timeout=220)
    return executable


def sample(output, executable, bridge, *, before=False, guarded=False):
    src, original = fixture(output)
    mtimes = {name: (src.parent / name).stat().st_mtime_ns for name in original}
    home = output / "home"
    home.mkdir()
    environment = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(output / "core"),
                       TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    if guarded:
        gate = output / "gate"
        gate.mkdir()
        environment.update(TEXEED_RESOURCE_SELECTION_GATE=str(gate), TEXEED_RESOURCE_BRIDGE=str(bridge.resolve()),
                           TEXEED_MAC_BRIDGE=str(HERE / "gate.py"))
        second = output / "second"
        second.mkdir()
        (second / "second.tex").write_bytes(b"\\documentclass{article}\n\\begin{document}\nSecond project.\n\\end{document}\n")
        (src.parent / "invalid.txt").write_bytes(b"\xff\xff\n")
    arguments = [executable.resolve(), src, *(["--before"] if before else [])]
    result = subprocess.run(arguments, env=environment, capture_output=True, text=True, timeout=40)
    (output / "probe.log").write_text(result.stdout + result.stderr)
    if result.returncode:
        print(result.stderr, flush=True)
        result.check_returncode()
    records = json.loads(result.stdout)
    assert all(sha256((src.parent / name).read_bytes()).hexdigest() == expected
               for name, expected in original.items())
    assert all((src.parent / name).stat().st_mtime_ns == expected for name, expected in mtimes.items())
    records.update(fixtureSHA256=original, fixtureUnchanged=True, fixtureModificationTimesUnchanged=True)
    (output / "native.json").write_text(json.dumps(records, ensure_ascii=False, indent=2) + "\n")
    return records


def paired(output, executable, baseline, bridge, baseline_bridge, revision, rounds):
    cases = [("baseline", baseline, baseline_bridge, True), ("candidate", executable, bridge, False)]
    rows = []
    for index in range(rounds + 2):
        for label, program, runtime, before in (cases if index % 2 == 0 else reversed(cases)):
            directory = output / f"{index + 1:02}-{label}"
            directory.mkdir()
            result = sample(directory, program, runtime, before=before)
            rows.append({"variant": label, "round": index + 1, "warmup": index < 2, **result["measurements"]})
    medians = {}
    for variant in ("baseline", "candidate"):
        matching = [row for row in rows if row["variant"] == variant and not row["warmup"]]
        medians[variant] = {
            stage: {metric: round(median(row[stage][metric] for row in matching), 3)
                    for metric in matching[0][stage]}
            for stage in ("referenced", "unreferenced", "pinned", "editable")
        }
    pairs = {}
    for row in rows:
        if not row["warmup"]:
            pairs.setdefault(row["round"], {})[row["variant"]] = row
    paired_delta = {
        stage: {metric: round(median(pair["candidate"][stage][metric] - pair["baseline"][stage][metric]
                                     for pair in pairs.values()), 3)
                for metric in metrics}
        for stage, metrics in medians["baseline"].items()
    }
    return {"baseline": revision, "hardware": platform.machine(),
            "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
            "swift": subprocess.check_output(["xcrun", "swiftc", "--version"], text=True).splitlines()[0],
            "fixtureSHA256": result["fixtureSHA256"], "medians": medians, "samples": rows,
            "pairedMedianDelta": paired_delta}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--revision", help="Historical Swift source to use with --before or as the paired baseline")
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--guarded", action="store_true", help="Hold real bridge results across later file or project selections")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    args = parser.parse_args()
    if args.baseline_bridge and (not args.revision or args.pairs < 1 or args.before or args.guarded):
        parser.error("paired mode requires --revision and positive --pairs, without --before or --guarded")
    if args.guarded and args.before:
        parser.error("the guarded replay checks the candidate selection route")
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="check-", dir=args.output.resolve()))
    print("Evidence", output, flush=True)
    bridge = args.bridge.resolve(strict=True)
    build_dir = output / "candidate"
    build_dir.mkdir()
    executable = args.probe or build(build_dir, args.revision if args.before else None)
    if args.baseline_bridge:
        baseline_dir = output / "baseline"
        baseline_dir.mkdir()
        baseline = args.baseline_probe or build(baseline_dir, args.revision)
        result = paired(output, executable, baseline, bridge, args.baseline_bridge.resolve(strict=True),
                        args.revision, args.pairs)
        (output / "paired.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps(result["medians"], ensure_ascii=False))
    else:
        print(json.dumps(sample(output, executable, bridge, before=args.before, guarded=args.guarded), ensure_ascii=False))


if __name__ == "__main__":
    main()
