"""Open KUMA-like branch sources in the native reader; no external model or media requests."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import statistics
import subprocess
import tempfile
from threading import Lock, Thread
import time

from fixture import FORMULA, MIXED, PICTURE_ALT, RIGHT_CELL, TABLE_ALT, create_branches, fixture

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = "src/TeXeed.Mac/Sources/TeXeedMac"


def build(root, folder, optimized):
    helper = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    source = folder / "Probe.swift"
    folder.mkdir(parents=True)
    shutil.copy2(HERE / source.name, source)
    exe = helper(root, folder, source, ("-O", "-j", "5") if optimized else ("-j", "8"), foreground=False)
    fonts = exe.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    return exe


def run(bridge, exe, folder, measuring=False, baseline=False, measure_return=False):
    home, project, storage = fixture(folder)
    home, project, folder = home.resolve(), project.resolve(), folder.resolve()
    sent = []
    lock = Lock()

    class Loopback(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"data":[{"id":"fixture"}]}')

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            with lock:
                index = len(sent)
                sent.append(body)
            (folder / f"request-{index}.json").write_text(json.dumps(body, ensure_ascii=False))
            for _ in range(750):
                if (folder / f"release-{index}").exists():
                    break
                time.sleep(.02)
            else:
                self.send_error(400, "fixture did not release request")
                return
            output = [dict(type="message",role="assistant",content=[dict(type="output_text",text=f"回环答复 {index}")])]
            wire = ("data: " + json.dumps(dict(type="response.completed", response=dict(output=output)), ensure_ascii=False)
                    + "\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", len(wire))
            self.end_headers()
            self.wfile.write(wire)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Loopback)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    (home / "ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="fixture",Profiles=[
        dict(Id="fixture",Name="Origin media mock",Kind="responses",Model="fixture",ReasoningEffort="",
             BaseUrl=f"http://127.0.0.1:{server.server_port}/v1")])))
    env = dict(os.environ,TEXEED_HOME=str(home),CFFIXED_USER_HOME=str(home),TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    try:
        ids = create_branches(bridge, project, env, include_right_cell=not measuring or measure_return)
        table = folder / "cases.json"
        table.write_text(json.dumps(ids))
        print("Evidence:", folder, flush=True)
        subprocess.run([exe, project, table, folder, *(["--measure"] if measuring else []), *(["--baseline"] if baseline else [])],
                       env=env, check=True, timeout=65)
        assert len(sent) == (0 if measuring else 6), len(sent)
        saved = json.loads(storage.read_text())["Conversations"]
        assert saved[0]["Draft"] == "源会话独立草稿" and saved[1]["Draft"] == "保留另一份草稿"
        if measuring:
            assert next(c for c in saved if c["Id"] == ids["table"])["Draft"] == "未发送的宽表草稿"
        else:
            source_order = ["table","mixed","formula","tableImage","picture","rightColumn"]
            for index, name in enumerate(source_order):
                child = next(c for c in saved if c["Id"] == ids[name])
                assert child["Draft"] == "" and len(child["Turns"]) == 1
                first = child["Turns"][0]
                assert first["Prompt"] == "合成首问 " + name and len(first["SentAnnotations"]) == 1
                anchor = first["SentAnnotations"][0]["AnswerAnchor"]
                payload = json.dumps(sent[index]["input"], ensure_ascii=False)
                assert "input_image" not in payload and anchor["Quote"].splitlines()[0] in payload
                if name == "table":
                    assert "字段与量块" in payload and "己末" in payload
                elif name == "mixed":
                    assert anchor["Quote"] == MIXED
                elif name == "formula":
                    assert anchor["Quote"] == FORMULA
                elif name == "rightColumn":
                    assert anchor["Quote"] == RIGHT_CELL
                else:
                    assert anchor["Quote"] == "[图片] " + (PICTURE_ALT if name == "picture" else TABLE_ALT)
        return json.loads((folder / "metrics.json").read_text())
    finally:
        for index in range(6):
            (folder / f"release-{index}").touch()
        server.shutdown()
        worker.join()
        server.server_close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--exe", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--measure-table-return", action="store_true",
                        help="Compare a working table baseline and measure returning to the sixth column")
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="media-",dir=args.output.resolve()))
    if not args.baseline:
        run(args.bridge,args.exe or build(ROOT,folder/"build",False),folder/"sample")
        return
    old = folder / "source"
    old.mkdir()
    snapshot = subprocess.check_output(mac_history.archive(args.baseline, SWIFT),cwd=ROOT)
    subprocess.run(["tar","-xf","-","-C",old],input=snapshot,check=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        before = pool.submit(build,old,folder/"previous",True)
        after = pool.submit(build,ROOT,folder/"candidate",True) if not args.exe else None
        versions = [("previous",before.result()),("candidate",args.exe or after.result())]
    pairs = []
    for name in range(args.pairs+2):
        row = {"warmup":name<2}
        for stage,exe in versions[::(-1 if name%2 else 1)]:
            row[stage] = run(args.bridge,exe,folder/f"p{name}-{stage}",measuring=True,
                             baseline=stage=="previous" and not args.measure_table_return,
                             measure_return=args.measure_table_return)
        pairs.append(row)
    medians = {stage:{k:statistics.median(p[stage]["measurement"][k] for p in pairs if not p["warmup"])
                for k in pairs[0][stage]["measurement"]} for stage,_ in versions}
    result = dict(baseline=args.baseline, medians=medians, pairs=pairs,
                  hardware=subprocess.check_output(["sysctl","-n","machdep.cpu.brand_string"],text=True).strip(),
                  macOS=subprocess.check_output(["sw_vers","-productVersion"],text=True).strip())
    (folder/"paired.json").write_text(json.dumps(result,indent=2,ensure_ascii=False)+"\n")
    print(json.dumps(medians,ensure_ascii=False))


if __name__ == "__main__":
    main()
