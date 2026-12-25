#!/usr/bin/env python3
"""Exercise the native attachment destination and bridge with a partly unreadable batch."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import platform
import runpy
import shutil
from statistics import median
import subprocess

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = ROOT / "tests/performance-fixtures/ai-attachment-drop/invalid-files.json"
SOURCE = "src/TeXeed.Mac/Sources/TeXeedMac"
OLD = "6364da1"
MEASURES = ("dispatchMilliseconds", "updatedMilliseconds", "settledMilliseconds", "netLiveHeapBytes", "visibleControls")


def save(path, document):
    path.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def build_probes(output):
    historical = output / "historical"
    historical.mkdir()
    archive = subprocess.check_output(mac_history.archive(OLD, SOURCE), cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", historical], input=archive, check=True)
    current = output / "current"
    shutil.copytree(ROOT / SOURCE, current / SOURCE)
    for root in (historical, current):
        controller = root / SOURCE / "AIWorkspaceController.swift"
        source = controller.read_text()
        original = "guard let window else { return }\n        NSAlert(error: error).beginSheetModal(for: window)"
        assert source.count(original) == 1
        # Read the actual error panel text without ordering a WindowServer sheet.
        controller.write_text(source.replace(original, "AttachmentAlertProbe.alert = NSAlert(error: error)"))
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O", "-j", "4")
    with ThreadPoolExecutor(max_workers=2) as pool:
        old = pool.submit(build, historical, output / "before", "Probe.swift",
                          (*flags, "-D", "AI_ATTACHMENT_MIXED_BATCH_BASELINE"), foreground=False)
        candidate = pool.submit(build, current, output / "after", "Probe.swift", flags, foreground=False)
        return dict(before=old.result(), candidate=candidate.result())


def seed(folder, fixture):
    project = folder / "Project"
    project.mkdir(parents=True)
    core = folder / "Core"
    home = folder / "Home"
    home.mkdir()
    contents = {
        fixture["validName"]: fixture["validText"].encode(),
        fixture["emptyName"]: b"",
        fixture["unsupportedName"]: b"\x01\x02\x03",
        "also-valid.txt": b"SECOND\n",
        "main.tex": b"\\documentclass{article}\n\\begin{document}Fixture.\\end{document}\n",
    }
    for name, data in contents.items():
        (project / name).write_bytes(data)
    (project / "alias.txt").symlink_to(project / fixture["validName"])
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    save(store, dict(ActiveConversationId="fixture", Conversations=[dict(
        Id="fixture", Title="附件夹具", Draft=fixture["draft"], UpdatedAt="2026-12-06T00:00:00Z",
        Permission=2, Turns=[], Entries=[],
    )]))
    return project, core, home, contents, store


def check_bridge(executable, environment, root, store, fixture, candidate):
    good, empty, unsupported = (fixture[key] for key in ("validName", "emptyName", "unsupportedName"))
    original = store.read_bytes()

    def add(names, partial):
        payload = dict(command="aiAttachmentAdd", conversationId="fixture", root=str(root), combineFileAttachments=True,
                       skipInvalidAttachmentFiles=partial,
                       attachments=[dict(kind="upload", path=str(root / name)) for name in names])
        process = subprocess.run([executable], input=json.dumps(payload), env=environment, capture_output=True, text=True, timeout=20)
        return json.loads(process.stdout)

    all_invalid = add([empty, unsupported], True)
    assert not all_invalid["ok"] and empty in all_invalid["error"] and store.read_bytes() == original, all_invalid
    strict = add([good, empty], False)
    assert not strict["ok"] and empty in strict["error"] and store.read_bytes() == original, strict
    mixed = add([empty, unsupported, "alias.txt", good], True)
    if candidate:
        current = mixed["result"]
        notice = current["attachmentNotice"]
        assert notice.index(empty) < notice.index(unsupported) < notice.index("alias.txt"), notice
        assert "符号链接" in notice, notice
        assert len(current["conversations"][0]["attachments"]) == 1, mixed
        subsequent = add(["also-valid.txt"], True)
        assert subsequent["result"]["attachmentNotice"] == "附件已添加到附件列表。", subsequent
        assert len(subsequent["result"]["conversations"][0]["attachments"]) == 2, subsequent
    else:
        assert not mixed["ok"] and store.read_bytes() == original, mixed
        subsequent = None
    return dict(allInvalid=all_invalid, explicitStrict=strict, mixed=mixed, subsequentValid=subsequent)


def run(binary, bridge, folder, fixture, arguments, candidate, measuring=False):
    project, core, home, contents, store = seed(folder, fixture)
    before_mtime = {name: (project / name).stat().st_mtime_ns for name in contents}
    env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge),
               CFFIXED_USER_HOME=str(home))
    process = subprocess.run([binary, project, FIXTURE, "--invalid-files", *arguments,
                              *(["--measure"] if measuring else [])], env=env, capture_output=True, text=True, timeout=30)
    (folder / "native.log").write_text(process.stdout + process.stderr)
    if process.returncode:
        print(process.stderr, flush=True)
        process.check_returncode()
    observed = json.loads(process.stdout)
    saved = json.loads(store.read_bytes())["Conversations"][0]
    assert saved["Draft"] == fixture["draft"], saved
    files = [file for entry in saved["Entries"] for file in entry["Files"]]
    assert [file["Name"] for file in files] == observed["accepted"], files
    if files:
        assert len(saved["Entries"]) == 1, saved
        entry = saved["Entries"][0]
        assert entry.get("AttachmentSelection", entry["Selected"]), entry
    for file in files:
        blob = file["BlobId"]
        content = (core / "ai/attachments" / blob).read_bytes()
        assert content == contents[file["Name"]] and blob == sha256(content).hexdigest().upper(), file
    for name, data in contents.items():
        path = project / name
        assert path.read_bytes() == data and path.stat().st_mtime_ns == before_mtime[name], name
    if not measuring and "--all-invalid" in arguments:
        observed["bridgeErrors"] = check_bridge(bridge, env, project, store, fixture, candidate)
    return observed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before-bridge", type=Path, required=True)
    parser.add_argument("--candidate-bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument("--use-probes", action="store_true")
    parser.add_argument("--pairs-only", action="store_true")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if args.use_probes:
        names = dict(before="before", candidate="after")
        probes = {key: output / name / "MarkdownLiveProbe.app/Contents/MacOS/MarkdownLiveProbe"
                  for key, name in names.items()}
    else:
        probes = build_probes(output)
    if args.compile_only:
        return
    bridges = {key: getattr(args, key + "_bridge").resolve() for key in probes}
    fixture = json.loads(FIXTURE.read_text())

    def replay(key, phase, flags, measuring=False):
        return run(probes[key], bridges[key], output / phase, fixture, flags, key == "candidate", measuring)

    if not args.pairs_only:
        scenarios = dict(drop=[], reverse=["--reverse"], upload=["--upload"], uploadReverse=["--upload", "--reverse"],
                         paste=["--paste", "--reverse"], allInvalid=["--all-invalid"], homogeneous=["--homogeneous"])
        observations = {}
        for key in probes:
            for name, flags in scenarios.items():
                observations[key + "-" + name] = replay(key, key + "-" + name, flags)
        save(output / "functional.json", observations)
        print("PASS AppKit drop in both orders, file selection completion, paste, all-invalid, and persisted snapshots", flush=True)
        return

    comparisons = {}
    for scenario, flags in (("mixed", []), ("homogeneous", ["--homogeneous"])):
        pairs = []
        for index in range(args.pairs + 1):
            versions = list(probes)
            if index % 2:
                versions.reverse()
            pair = {key: replay(key, f"{scenario}-{index:02}-{key}", flags, True) for key in versions}
            if index:
                pairs.append(pair)
        comparisons[scenario] = dict(pairs=pairs, pairedMedians={
            metric: median(pair["candidate"][metric] - pair["before"][metric] for pair in pairs) for metric in MEASURES
        })
        print(scenario, comparisons[scenario]["pairedMedians"], flush=True)
    save(output / "native.json", dict(before=OLD, platform=platform.mac_ver()[0], architecture=platform.machine(),
                                     fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(), results=comparisons))


if __name__ == "__main__":
    main()
