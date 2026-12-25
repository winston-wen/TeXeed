#!/usr/bin/env python3
"""Replay the Windows AI-answer picture fixture in an offscreen native AppKit window."""
import argparse
import base64
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
from statistics import median
import struct
import subprocess
import tempfile
from threading import Thread
import time
import zlib

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
STAMP = "2026-12-05T02:00:00Z"
DRAFT = "图片夹具的未发送草稿"
COMMENT = "查看图片中的四个颜色。"
LONG_ALT = ("海盐刻度 Calibration blueprint 2026 左缘标记 first datum point 白鹭样本 maximum width reference "
            "蓝色读数 Screen coordinate 1024 深色边界 alignment verification 第二行末尾 figure caption constraint "
            "浅色背景 TextBlock wrapped mixed Latin 数字与冬青中文连续标注 baseline measurement 锚点保持 "
            "vertical position compare 最后一段 end marker 末尾红线")
KUMA_STATUS = ROOT / "tests/performance-baselines/macos-ai-picture-status-20261209/kuma.json"
PICTURES = (
    ("alt", "四色角 · 有描述", "art/large corners.png", 1600, 1152, ("E53935", "43A047", "1E88E5", "FDD835")),
    ("no-alt", "", "art/no alt.png", 912, 720, ("8E24AA", "00ACC1", "FB8C00", "607D8B")),
    ("data", "内嵌四色", "art/data inline.png", 96, 72, ("D81B60", "5E35B1", "00897B", "C0CA33")),
    ("http", "回环四色", "art/loopback corners.png", 144, 112, ("6D4C41", "3949AB", "7CB342", "F4511E")),
)


def png(width, height, colors):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    top_left, top_right, bottom_left, bottom_right = map(bytes.fromhex, colors)
    top = b"\0" + top_left * (width // 2) + top_right * (width - width // 2)
    bottom = b"\0" + bottom_left * (width // 2) + bottom_right * (width - width // 2)
    rows = top * (height // 2) + bottom * (height - height // 2)
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


class Images(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.server.requests.append(self.path)
        if self.path.startswith("/held-picture.png?"):
            for _ in range(750):
                if self.server.gate.exists():
                    self.send_error(404)
                    return
                time.sleep(0.02)
            self.send_error(504)
            return
        if self.path != "/four-corners.png":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(self.server.image)))
        self.end_headers()
        self.wfile.write(self.server.image)


def seed(project, core, directory, port, status_width=None):
    cases, turns = [], []
    for index, (kind, alt, path, width, height, colors) in enumerate(PICTURES, 1):
        pixels = png(width, height, colors)
        asset = project / path
        asset.parent.mkdir(exist_ok=True)
        asset.write_bytes(pixels)
        destination = path.replace(" ", "%20")
        if kind == "data":
            destination = "data:image/png;base64," + base64.b64encode(pixels).decode("ascii")
        elif kind == "http":
            destination = f"http://127.0.0.1:{port}/four-corners.png"
            if status_width:
                alt = LONG_ALT
                destination = f"http://127.0.0.1:{port}/held-picture.png?width={status_width}"
        turn_id = f"answer-image-{kind}"
        segment_id = turn_id + "-body"
        prefix = f"图前{index}。\n\n"
        if status_width and kind == "http":
            prefix = "".join(f"前置图文标记 {n}。\n\n" for n in range(12)) + prefix
        markup = f"![{alt}]({destination})"
        answer = prefix + markup + f"\n\n图后{index}。"
        if status_width and kind == "http":
            answer += ("\n\n| 窄列 | 第二列 | 第三列 | 第四列 |\n"
                       "| --- | --- | --- | --- |\n"
                       f"| ![窄单元格 TableCell A1 彩色量块]({destination}) | "
                       + " | ".join(["校验整张表的图片占位宽度与本格裁切"] * 3) + " |")
        case = dict(kind=kind, alternative=alt, file=path, destination=destination, width=width, height=height,
                    colors=colors, turnId=turn_id, segmentId=segment_id, offset=len(prefix), length=len(markup),
                    quote=("[图片] " + alt).strip(), clipboard="[图片] " + alt)
        cases.append(case)
        question = f"图片夹具 {index}"
        turns.append(dict(Id=turn_id, Question=question, Prompt=question, Answer=answer, CreatedAt=STAMP,
                          SentAt=STAMP, AnsweredAt=STAMP, EndedAt=STAMP,
                          Segments=[dict(Id=segment_id, Kind="final", Text=answer, CreatedAt=STAMP)]))
    conversation = dict(Id="root", Title="会话图片夹具", Permission=2, Draft=DRAFT, Turns=turns)
    data = dict(ActiveConversationId="root", Conversations=[conversation])
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True, exist_ok=True)
    store.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    manifest = directory / "fixture.json"
    manifest.write_text(json.dumps(dict(cases=cases, draft=DRAFT, comment=COMMENT), ensure_ascii=False), encoding="utf-8")
    return store, manifest


def verify_persisted(store, project):
    notebook = json.loads(store.read_text(encoding="utf-8"))
    parent = next(c for c in notebook["Conversations"] if c["Id"] == "root")
    child, = [c for c in notebook["Conversations"] if c.get("ParentConversationId") == "root"]
    assert parent["Draft"] == DRAFT
    assert not child["Turns"]
    note = next(e for e in parent["Entries"] if e.get("Question") == COMMENT)

    def check(anchor, row):
        kind, alt, path, *_ = row
        source = project / path
        assert anchor["TurnId"] == f"answer-image-{kind}", anchor
        assert anchor["SegmentId"] == f"answer-image-{kind}-body", anchor
        assert anchor["Quote"] == ("[图片] " + alt).strip(), anchor
        assert anchor["Offset"] == 6 and anchor["Length"] == len(f"![{alt}]({path.replace(' ', '%20')})"), anchor
        assert anchor["PreviewKind"] == "image" and anchor["PreviewImageUri"] == source.as_uri(), anchor
        assert anchor["PreviewBefore"].strip().startswith("图前"), anchor
        assert anchor["PreviewAfter"].strip().startswith("图后"), anchor

    check(note["AnswerAnchor"], PICTURES[0])
    check(child["BranchAnchor"], PICTURES[1])


def build_baseline(build, run, revision, supports_images, preview=False, ready_controls=False):
    before = run / "previous"
    before.mkdir()
    archive = subprocess.check_output(mac_history.archive(revision, "src/TeXeed.Mac/Sources/TeXeedMac"), cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", before], input=archive, check=True)
    flag = ("AI_PICTURE_STATUS_BASELINE" if ready_controls else
            "AI_ANSWER_PICTURE_FLOW_BASELINE" if supports_images else "AI_IMAGE_BASELINE")
    flags = ("-O", "-j", "4") if preview else ("-O", "-j", "4", "-D", flag)
    return build(before, run / "build-before", "Probe.swift", flags, foreground=False)


def verify_preview_geometry(sample, matching_font):
    reference = ROOT / "tests/performance-baselines/macos-ai-picture-preview-20261208/kuma.json"
    windows = json.loads(reference.read_text(encoding="utf-8"))
    mac = sample["geometry"]

    def near(actual, expected, label, tolerance=0.01):
        assert len(actual) == len(expected) and all(abs(a - b) < tolerance for a, b in zip(actual, expected)), (
            label, actual, expected
        )

    for key in ("outer", "client", "scroll"):
        near(mac[key], windows[key], key)
    if matching_font:
        near(mac["toolbar"], windows["toolbar"], "toolbar")
        for actual, (label, *rect) in zip(mac["items"], windows["toolbarItems"], strict=True):
            assert actual["label"] == label, actual
            near(actual["frame"], rect, label)
        assert mac["items"][1]["fontName"] == "MicrosoftYaHeiUI" and mac["items"][1]["fontSize"] == 12
    for entry in mac["titleBar"]:
        role = entry["id"].rsplit(".", 1)[-1]
        if role in ("minimize", "maximize", "close"):
            near(entry["frame"], windows["titleBar"][role], role)
    for stage in ("fit", "plus", "actual"):
        # AppKit paints the clip edge on the device pixel grid. The enclosing
        # logical viewport, scrollbar frames and image sizes are measured separately.
        near(mac[stage]["clip"], windows[stage]["clip"], stage + " clip", 0.3)
        near(mac[stage]["picture"], windows[stage]["picture"], stage + " picture", 0.3)
        assert mac[stage]["scale"] == windows[stage]["scale"], stage
    for rail in ("horizontalRail", "verticalRail"):
        near(mac["actual"][rail], windows["actual"][rail], rail)
    near(mac["panned"]["offset"], windows["panned100Percent"], "two-axis pan")
    near(mac["fitAgain"]["offset"], windows["fitAfterPan"], "pan reset", 0.3)
    assert "verticalRail" not in mac["fitAgain"] and "horizontalRail" not in mac["fitAgain"]
    resize = windows["fitWindowResize"][0]
    near(mac["smallerFit"]["clip"][2:], resize["viewport"], "small viewport", 0.3)
    near(mac["smallerFit"]["picture"][2:], resize["pictureSize"], "small fit")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/ai-answer-image/native")
    parser.add_argument("--probe", type=Path, help="Reuse the native fixture executable")
    parser.add_argument("--measure-pairs", type=int, default=0)
    parser.add_argument("--heap-snapshots", action="store_true", help="Save malloc zone contents after each measured sample")
    parser.add_argument("--preview-only", action="store_true", help="Measure the owned image preview window")
    parser.add_argument("--preview-lifecycle", action="store_true", help="Exercise image preview minimize, Dock restore and focus in the foreground")
    parser.add_argument("--status", action="store_true", help="Hold a real image request and then return HTTP 404")
    parser.add_argument("--matching-font-directory", type=Path,
                        default=Path.home() / "Library/Application Support/TeXeed/Fonts/WindowsUI")
    parser.add_argument("--baseline-commit")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-already-supports-images", action="store_true")
    parser.add_argument("--baseline-ready-controls", action="store_true", help="Wait for mounted picture controls in both builds")
    parser.add_argument("--baseline-probe", type=Path, help="Reuse the optimized historical fixture executable")
    args = parser.parse_args()
    if args.measure_pairs and not (args.baseline_commit and args.baseline_bridge):
        parser.error("--measure-pairs needs the matching --baseline-commit and --baseline-bridge")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="images-"))
    print("Evidence:", run, flush=True)
    project, core, home = (run / name for name in ("Project", "Core", "Home"))
    project.mkdir()
    home.mkdir()
    fonts = args.matching_font_directory
    matching_font = (args.preview_only or args.preview_lifecycle) and (fonts / "msyh.ttc").is_file()
    if matching_font:
        private = home / "Library/Application Support/TeXeed/Fonts/WindowsUI"
        private.parent.mkdir(parents=True)
        private.symlink_to(fonts.resolve(), target_is_directory=True)
    build_probe = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    probe_source = run / "Probe.swift"
    shutil.copy2(HERE / probe_source.name, probe_source)

    def build(root, result, _, flags, **options):
        return build_probe(root, result, probe_source, flags, **options)

    flags = ("-O", "-j", "4") if args.measure_pairs else ("-j", "4")
    executable = args.probe or build(ROOT, run / "build", "Probe.swift", flags, foreground=False)

    def add_reading_font(binary):
        font = ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf"
        fonts = binary.parents[1] / "Resources/Assets/Fonts"
        fonts.mkdir(parents=True, exist_ok=True)
        shutil.copy2(font, fonts / font.name)

    if args.status or args.baseline_ready_controls:
        add_reading_font(executable)
    env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home))
    with ThreadingHTTPServer(("127.0.0.1", 0), Images) as server:
        server.requests = []
        server.gate = run / "release-http"
        _, _, _, width, height, colors = PICTURES[-1]
        server.image = png(width, height, colors)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            store, manifest = seed(project, core, run, server.server_port, 876 if args.status else None)
            initial = store.read_bytes()

            def replay(binary, runtime, suffix, *options):
                store.write_bytes(initial)
                sample_env = dict(env, TEXEED_MAC_BRIDGE=str(runtime.resolve()))
                if args.heap_snapshots and suffix.startswith("perf-"):
                    sample_env["TEXEED_PICTURE_HEAP_SNAPSHOT"] = str(run / f"{suffix}-heap.txt")
                    sample_env["MallocStackLogging"] = "1"
                result = subprocess.run([binary, project, manifest, *options], timeout=55, capture_output=True, text=True,
                                        env=sample_env)
                (run / f"{suffix}.log").write_text(result.stdout + result.stderr, encoding="utf-8")
                print(result.stdout + result.stderr, end="", flush=True)
                result.check_returncode()
                return result.stdout

            if args.status:
                windows = json.loads(KUMA_STATUS.read_text())["long"]
                for width in (876, 450):
                    seed(project, core, run, server.server_port, width)
                    initial = store.read_bytes()
                    measured = json.loads(replay(executable, args.bridge, f"status-{width}", "--status", str(width), str(server.gate)))
                    reference = windows["runs"][str(width)]
                    for state in ("held", "failed"):
                        status = measured[state]
                        assert status["anchorHeight"] == windows["lineHeight"], status
                        assert status["anchorBaseline"] == windows["baseline"], status
                        assert status["box"][2:] == [reference["width"], len(reference[state]) * windows["lineHeight"]], status
                        assert [line["text"].rstrip() for line in status["drawnLines"]] == reference[state], status
                    server.gate.unlink()
                return
            if args.preview_lifecycle:
                replay(executable, args.bridge, "preview-lifecycle", "--preview-lifecycle")
                return
            if args.preview_only:
                if not args.measure_pairs:
                    preview = replay(executable, args.bridge, "preview", "--preview")
                    verify_preview_geometry(json.loads(preview), matching_font)
                    return
                historical = args.baseline_probe or build_baseline(build, run, args.baseline_commit, True, preview=True)
                variants = [("before", historical, args.baseline_bridge), ("candidate", executable, args.bridge)]
                samples = []
                for pair in range(args.measure_pairs + 1):
                    for name, binary, runtime in (variants if pair % 2 == 0 else reversed(variants)):
                        raw = replay(binary, runtime, f"preview-{pair}-{name}", "--preview")
                        sample = json.loads(raw)
                        if name == "candidate":
                            verify_preview_geometry(sample, matching_font)
                        if pair:
                            samples.append(dict(sample, variant=name, pair=pair))
                metrics = ("openMilliseconds", "interactionMilliseconds", "settledMilliseconds", "netLiveHeapBytes",
                           "settledLiveHeapBytes", "visibleControls", "visibleViews")
                medians = {name: {key: median(sample[key] for sample in samples if sample["variant"] == name)
                                  for key in metrics} for name, *_ in variants}
                report = dict(baselineCommit=args.baseline_commit, medians=medians, samples=samples)
                (run / "preview-performance.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
                return

            replay(executable, args.bridge, "native")
            verify_persisted(store, project)
            assert server.requests == ["/four-corners.png"], server.requests
            print("PASS persisted image annotation and branch, untouched draft, one local HTTP fetch")
            if not args.measure_pairs:
                return

            historical = args.baseline_probe or build_baseline(build, run, args.baseline_commit,
                                                               args.baseline_already_supports_images,
                                                               ready_controls=args.baseline_ready_controls)
            if args.baseline_ready_controls:
                add_reading_font(historical)
            server.requests.clear()
            samples = []
            variants = [("before", historical, args.baseline_bridge), ("candidate", executable, args.bridge)]
            for width in (620, 430):
                for pair in range(args.measure_pairs + 1):
                    order = variants if pair % 2 == 0 else list(reversed(variants))
                    for name, binary, runtime in order:
                        raw = replay(binary, runtime, f"perf-{width}-{pair}-{name}", str(width))
                        if pair:
                            samples.append(dict(json.loads(raw), variant=name, pair=pair))
            assert len(server.requests) == (4 if args.baseline_already_supports_images else 2) * (args.measure_pairs + 1), server.requests
            metrics = ("firstAnswerMilliseconds", "readyMilliseconds", "settledMilliseconds", "netLiveHeapBytes",
                       "netPurgeableHeapBytes", "visibleControls", "visibleViews", "imagesResolved")
            metrics = [key for key in metrics if all(key in sample for sample in samples)]
            medians = {
                f"{width}/{name}": {key: median(sample[key] for sample in samples if
                                     sample["width"] == width and sample["variant"] == name) for key in metrics}
                for width in (620, 430) for name, *_ in variants
            }
            report = dict(baselineCommit=args.baseline_commit, medians=medians, samples=samples)
            (run / "performance.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        finally:
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    main()
