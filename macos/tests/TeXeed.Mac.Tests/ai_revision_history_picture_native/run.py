#!/usr/bin/env python3
"""Open the same three saved revisions through the AppKit history window."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import sys
import platform
import runpy
from statistics import median
from struct import pack
import subprocess
import tempfile
from threading import Thread
import time
from zlib import crc32

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = ROOT / "tests/performance-fixtures/ai-revision-history-pictures/versions.json"
REUSE_IMAGE = HERE.parent / "ai_answer_image_native/run.py"
REUSE_BUILD = HERE.parent / "markdown_live_native/run.py"
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")


class DelayedImage(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != "/old-version.png":
            self.send_error(404)
            return
        (self.server.gate / "requested").touch()
        stop = time.monotonic() + 8
        while not (self.server.gate / "release").exists():
            if time.monotonic() >= stop:
                self.send_error(408)
                return
            time.sleep(0.02)
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(self.server.image)))
        self.end_headers()
        self.wfile.write(self.server.image)
        (self.server.gate / "returned").touch()


def seed(fixture, project, core, png, delay_url=None, leading=False, dpi=None, ordinary=False, first_line=False,
         keyboard_rows=3):
    project.mkdir()
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}\nHistory.\n\\end{document}\n")
    versions = []
    for item in fixture["versions"]:
        picture = project / item["file"]
        picture.parent.mkdir(exist_ok=True)
        payload = png(item["width"], item["height"], (item["color"],) * 4)
        if dpi is not None:
            ppm = round(dpi / 0.0254)
            chunk = b"pHYs" + pack(">IIB", ppm, ppm, 1)
            payload = payload[:33] + pack(">I", 9) + chunk + pack(">I", crc32(chunk)) + payload[33:]
        picture.write_bytes(payload)
        paragraphs = [item["marker"] + "。", f"![{item['alt']}]({item['file']})", "图后标记。"]
        if leading:
            paragraphs = ["第一段额外标记。", "第二段额外标记。", *paragraphs]
        if item["id"] == "original" and delay_url:
            paragraphs.append(f"![延迟旧图]({delay_url})")
        versions.append(dict(Id=item["id"], Author=item["author"], At=item["timestamp"],
            Sources={"body": "\n\n".join(paragraphs)}, Rows=[
                dict(Id=f"body/{index}", SegmentId="body", Text=text, Level=0, Locked=False, Links=[])
                for index, text in enumerate(paragraphs)
            ]))
    original = versions[0]["Sources"]["body"]
    for index in range(len(versions), keyboard_rows):
        time = datetime(2026, 12, 9, tzinfo=timezone.utc) + timedelta(seconds=index)
        versions.append(dict(versions[-1], Id=f"history-{index}", At=time.isoformat()))
    stamp = fixture["versions"][0]["timestamp"]
    turn = dict(Id="exercise", Question=fixture["question"], Prompt=fixture["question"], Answer=original,
                Segments=[dict(Id="body", Kind="final", Text=original, CreatedAt=stamp)],
                CreatedAt=stamp, SentAt=stamp, AnsweredAt=stamp, RevisionHistory=versions)
    if ordinary:
        source = versions[-1]["Sources"]["body"]
        if first_line:
            source = source[source.index("!["):]
        turn.update(Answer=source, Segments=[
            dict(Id="preceding", Kind="text", Text="另一答复段标记。", CreatedAt=stamp),
            dict(Id="body", Kind="final", Text=source, CreatedAt=stamp)])
        turn.pop("RevisionHistory")
    conversation = dict(Id="root", Title="编辑历史图片夹具", Draft=fixture["draft"], Turns=[turn],
                        SharedDocument={"Source": "AI 文稿", "Comments": [{"Text": "评论"}]}, CommentDrafts={"draft": "未发评论"})
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    save_json(store, dict(ActiveConversationId="root", Conversations=[conversation]))
    return store


def save_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def verify_legacy(fixture, folder, bridge, png):
    folder.mkdir()
    core, project = (folder / item for item in ("Core", "Project"))
    store = seed(fixture, project, core, png)
    original = store.read_bytes()

    def request(command, **arguments):
        body = dict(command=command, root=str(project), conversationId="root", **arguments)
        result = subprocess.run([bridge], input=json.dumps(body), env=dict(os.environ, TEXEED_HOME=str(core)),
                                capture_output=True, check=True, text=True, timeout=10)
        reply = json.loads(result.stdout)
        assert reply["ok"], reply
        return reply["result"]

    page = request("aiRevisionHistory", turnId="exercise")
    assert page["versionId"] == "ai" and store.read_bytes() == original
    request("aiHistoryRename", text="新标题")
    request("aiDraft", text="更新草稿")
    old = json.loads(original)["Conversations"][0]
    new = json.loads(store.read_text())["Conversations"][0]
    preserved = ("SharedDocument", "CommentDrafts")
    assert all(new[key] == old[key] for key in preserved)
    before, after = old["Turns"][0], new["Turns"][0]
    assert before["Answer"] == after["Answer"] and len(before["RevisionHistory"]) == len(after["RevisionHistory"])
    for previous, current in zip(before["RevisionHistory"], after["RevisionHistory"]):
        assert all(previous[key] == current[key] for key in ("Id", "Author", "Sources"))
    assert new["Title"] == "新标题" and new["Draft"] == "更新草稿"
    return {"historyReadByteIdentical": True, "renameAndDraftUpdated": True, "legacyKeysRetained": preserved,
            "originalAnswerAndSavedVersionsRetained": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--before", help="Run seven paired samples with this source revision")
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-revision-history-pictures")
    parser.add_argument("--probe", type=Path, help="Reuse a compiled probe")
    parser.add_argument("--baseline-probe", type=Path, help="Reuse a compiled historical probe")
    parser.add_argument("--geometry", action="store_true", help="Record native line boxes and actual painted pixels at two widths")
    parser.add_argument("--preview-action", action="store_true", help="Also run a separate native modal preview activation")
    parser.add_argument("--keyboard-matrix", action="store_true", help="Record keys from both closed and open version selectors")
    parser.add_argument("--verify-keys", action="store_true", help="Require the KUMA keyboard results")
    parser.add_argument("--keyboard-rows", type=int, choices=(3, 48), default=3)
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("The pair count must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="history-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    fixture = json.loads(FIXTURE.read_text())
    png = runpy.run_path(str(REUSE_IMAGE))["png"]
    build = runpy.run_path(str(REUSE_BUILD))["build_probe"]
    build.__globals__["HERE"] = HERE
    candidate = args.probe or build(ROOT, run / "candidate", "Probe.swift", ("-O", "-j", "4"), foreground=False)

    def replay(executable, name, gate=None, url=None, leading=False, geometry=False, dpi=None, preview=False,
               ordinary=False, first_line=False, keyboard=False, verify_keys=False):
        folder = run / name
        core, project, home = (folder / item for item in ("Core", "Project", "Home"))
        home.mkdir(parents=True)
        store = seed(fixture, project, core, png, url, leading=leading, dpi=dpi, ordinary=ordinary, first_line=first_line,
                     keyboard_rows=args.keyboard_rows if keyboard else 3)
        notebook = store.read_bytes()
        environment = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
        command = [str(executable), str(project), str(FIXTURE)]
        if gate:
            command += [str(gate), "--delayed"]
        if geometry:
            command += ["--geometry"]
        if preview:
            command += ["--preview-action"]
        if ordinary:
            command += ["--ordinary"]
        if keyboard:
            command += ["--keyboard-matrix"]
            if verify_keys:
                command += ["--verify-keys"]
        result = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=55)
        (folder / "probe.log").write_text(result.stdout + result.stderr, encoding="utf-8")
        if result.returncode:
            print(result.stderr, flush=True)
            result.check_returncode()
        if ordinary:
            # The project reader, unlike the history window, may save its
            # reading location and normalize implicit bridge defaults.
            before, after = (json.loads(data)["Conversations"][0] for data in (notebook, store.read_bytes()))
            for key in ("Draft", "SharedDocument", "CommentDrafts"):
                assert before[key] == after[key], key
            body = lambda conversation: [(t["Id"], t["Question"], t["Answer"],
                [(part["Id"], part["Kind"], part["Text"]) for part in t["Segments"]]) for t in conversation["Turns"]]
            assert body(before) == body(after), "Reading pictures changed the stored conversation"
        else:
            assert store.read_bytes() == notebook, "Browsing history changed the persisted notebook"
        return json.loads(result.stdout)

    def historical_probe():
        if args.baseline_probe:
            return args.baseline_probe
        previous = run / "previous"
        previous.mkdir()
        archive = subprocess.check_output(mac_history.archive(args.before, str(SOURCE)), cwd=ROOT)
        subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
        flags = ["-O", "-j", "4", "-D", "AI_HISTORY_PICTURE_ANCHOR_BASELINE"]
        if "init(page: AIRevisionHistoryPage, projectRoot:" not in (previous / SOURCE / "AIRevisionHistoryDialog.swift").read_text():
            flags += ["-D", "AI_HISTORY_PICTURES_BASELINE"]
        return build(previous, run / "baseline", "Probe.swift", tuple(flags), foreground=False)

    if args.keyboard_matrix:
        if not args.before and not args.baseline_probe:
            save_json(run / "keyboard-matrix.json", replay(candidate, "keyboard", keyboard=True, verify_keys=args.verify_keys))
            return
        baseline = historical_probe()
        samples = []
        for index in range(args.pairs + 1):
            pair = {}
            variants = [("before", baseline), ("candidate", candidate)]
            for name, binary in variants[::(-1 if index % 2 else 1)]:
                pair[name] = replay(binary, f"keyboard-{index}-{name}", keyboard=True,
                                    verify_keys=args.verify_keys and name == "candidate")
            if index:
                samples.append(pair)
            print(f"Keyboard pair {index}/{args.pairs}", flush=True)
        save_json(run / "keyboard-paired.json", dict(before=args.before, arch=platform.machine(),
                  macOS=platform.mac_ver()[0], versions=args.keyboard_rows, pairs=samples))
        return
    save_json(run / "functional.json", replay(candidate, "functional", geometry=args.geometry))
    if args.geometry:
        save_json(run / "leading.json", replay(candidate, "leading", leading=True, geometry=True))
        save_json(run / "dpi-192.json", replay(candidate, "dpi-192", geometry=True, dpi=192))
        ordinary = [replay(candidate, "ordinary", ordinary=True, dpi=96),
                    replay(candidate, "ordinary-leading", ordinary=True, leading=True, dpi=96),
                    replay(candidate, "ordinary-first-line", ordinary=True, first_line=True, dpi=96)]
        save_json(run / "ordinary.json", ordinary)
    if args.preview_action:
        save_json(run / "preview.json", replay(candidate, "preview", preview=True))
    save_json(run / "legacy.json", verify_legacy(fixture, run / "legacy", args.bridge.resolve(), png))
    gate = run / "image-gate"
    gate.mkdir()
    with ThreadingHTTPServer(("127.0.0.1", 0), DelayedImage) as server:
        server.gate = gate
        server.image = png(90, 60, ("A34B70",) * 4)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            result = replay(candidate, "late-image", gate, f"http://127.0.0.1:{server.server_port}/old-version.png")
        finally:
            server.shutdown()
            thread.join()
        assert result["rapidSelectionVerified"] and result["capturedQuoteAlternateTextVerified"]
        save_json(run / "late-image.json", result)
    print("PASS saved AI/user/original pictures, layout, and late-image isolation", flush=True)
    if not args.before:
        return

    baseline = historical_probe()
    if args.geometry:
        save_json(run / "before-geometry.json", replay(baseline, "before-geometry", geometry=True))
    samples = []
    for index in range(args.pairs + 1):
        sample = {}
        variants = [("before", baseline), ("candidate", candidate)]
        for name, binary in variants[::(-1 if index % 2 else 1)]:
            sample[name] = replay(binary, f"pair-{index:02}-{name}")
        if index:
            samples.append(sample)
        print(f"Paired run {index}/{args.pairs}", flush=True)
    fields = ("openedMilliseconds", "settledMilliseconds", "netLiveHeapBytes")
    paired_deltas = {key: median(sample["candidate"][key] - sample["before"][key] for sample in samples) for key in fields}
    save_json(run / "native.json", dict(before=args.before, macOS=platform.mac_ver()[0], arch=platform.machine(),
              fixtureSHA256=sha256(FIXTURE.read_bytes()).hexdigest(), pairs=samples, pairedMedianDelta=paired_deltas))
    print(paired_deltas, flush=True)


if __name__ == "__main__":
    main()
