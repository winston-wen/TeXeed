#!/usr/bin/env python3
"""Compare ordinary AI decisions with the preceding AppKit release using a loopback model."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
from statistics import median
import subprocess
import tempfile
from threading import Thread

HERE = Path(__file__).resolve().parent
SUPPORT = runpy.run_path(str(HERE.parent / "ai_related_revision_native/run.py"))
ROOT, SOURCE = SUPPORT["ROOT"], SUPPORT["SOURCE"]
KUMA = json.loads((ROOT / "tests/performance-baselines/macos-ai-project-decision-20261207/kuma.json").read_text())
FEEDBACK = "第一行：只归组已有证据。\n第二行：保留待核条目的原顺序。"


def trial(executable, bridge, directory, phase):
    project = directory / "project"
    project.mkdir(parents=True)
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}Probe\\end{document}\n")
    home = directory / "core"
    user_home = directory / "user"
    user_home.mkdir()
    store = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps(dict(ActiveConversationId="root", FutureNotebook={"keep": True}, Conversations=[
        dict(Id="root", Title="选择路线", Permission=2, Turns=[]),
        dict(Id="other", Title="独立草稿", Permission=2, Draft="尚未发送的草稿", Turns=[]),
    ]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(user_home), TEXEED_MAC_BRIDGE=str(bridge))
    request_fixture = directory / "fixture.json"
    request_fixture.write_text(json.dumps(dict(question=KUMA["question"], options=KUMA["options"], feedback=FEEDBACK), ensure_ascii=False))
    env["TEXEED_DECISION_FIXTURE"] = str(request_fixture)
    requests, errors = [], []
    fallback = phase in ("baseline", "control-before")
    plain = phase.startswith("control-")
    expected = {"option": "用户选择：" + KUMA["options"][1]["label"], "feedback": "用户意见：" + FEEDBACK,
                "close": "用户关闭了询问，未作决定；不要擅自代选。",
                "icon-close": "用户关闭了询问，未作决定；不要擅自代选。"}

    class Model(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            try:
                payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                requests.append(payload)
                tools = {item["name"] for entry in payload.get("tools", []) for item in entry.get("tools", [entry])
                         if item.get("name")}
                assert "shell" not in tools and "replace_source" not in tools, tools
                assert ("ask_user" in tools) == (not fallback), tools
                if plain:
                    assert len(requests) == 1
                    reply = SUPPORT["outcome"]("继续结果：普通答复")
                elif len(requests) == 1:
                    reply = SUPPORT["function"]("ask_user", "decision", question=KUMA["question"], options=KUMA["options"])
                else:
                    assert len(requests) == 2 and phase != "stop"
                    returned, = [item["output"] for item in payload["input"] if item.get("type") == "function_call_output"]
                    if fallback:
                        assert "用户选择：" not in returned and "用户意见：" not in returned, returned
                    else:
                        assert returned == expected[phase], returned
                    reply = SUPPORT["outcome"]("继续结果：" + returned)
                response = {"type": "response.completed", "response": {"id": f"loopback-{len(requests)}",
                            "status": "completed", "output": [reply]}}
                data = ("data: " + json.dumps(response, ensure_ascii=False) + "\n\n").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            except (AssertionError, KeyError, ValueError, TypeError) as error:
                errors.append(repr(error))
                self.send_error(422, "Fixture mismatch")

    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            response = subprocess.run([bridge], input=json.dumps(dict(command="aiConfigure", root=str(project),
                aiProfile=dict(id="loopback", name="Mock", baseUrl=f"http://127.0.0.1:{server.server_port}/v1",
                    model="fixture", reasoningEffort="", kind="responses"), activateProfile=True)),
                env=env, text=True, capture_output=True, check=True, timeout=20)
            assert json.loads(response.stdout)["ok"], response
            probe = subprocess.run([executable, project, phase], env=env, text=True, capture_output=True, timeout=30)
            (directory / "probe.log").write_text(probe.stdout + probe.stderr)
            assert probe.returncode == 0 and not errors, (phase, probe.stdout, probe.stderr, errors)
            assert len(requests) == (1 if phase == "stop" or plain else 2), len(requests)
        finally:
            server.shutdown()
            worker.join()
    book = json.loads(store.read_text())
    assert book["FutureNotebook"] == {"keep": True}
    root, other = book["Conversations"]
    assert not root["Draft"] and other["Draft"] == "尚未发送的草稿" and not other["Turns"]
    turn, = root["Turns"]
    if phase not in ("stop", "baseline") and not plain:
        assert expected[phase] in turn["Answer"], turn
    return json.loads(probe.stdout.strip().splitlines()[-1])


def compare_layout(phases):
    role_suffix = {"outerScroll": "Scroll", "mainStack": "Stack", "explanation": "Question",
                   "buttonPanel": "Choices", "feedback": "Opinion", "input": "OpinionScroll", "submit": "提交"}
    differences = {}
    for phase, index in (("initial", 0), ("feedback", 3)):
        mac = phases["feedback"][phase]
        win = KUMA["states"][index]
        seen = {role["label"].removeprefix("TeXeed.AI.ProjectDecision."): role["box"] for role in mac["roles"]}
        def same(label, left, right, tolerance=1e-6):
            distance = max(abs(a-b) for a,b in zip(left, right, strict=True))
            assert distance <= tolerance, (phase, label, left, right, distance)
            differences[phase + "/" + label] = distance
        same("client", mac["client"], win["client"][2:], tolerance=0.5)
        same("baselines", mac["baselines"], win["baselines"])
        for key, suffix in role_suffix.items():
            expected = win["roles"][key]["box"]
            if expected is not None:
                # The AppKit child scroll view starts inside the enclosing 1-point native outline.
                if key == "input":
                    expected = [expected[0] + 1, expected[1] + 1, expected[2] - 2, expected[3] - 2]
                same(key, seen[suffix], expected)
        for button in win["roles"]["buttons"]:
            same(button["caption"], seen[button["caption"]], button["box"])
    return differences


def build(directory, source, resources):
    flags = ["-D", "TEXEED_PROJECT_DECISION"] if (source / SOURCE / "AIUserDecisionDialog.swift").is_file() else []
    return SUPPORT["build"](source, directory, resources, flags, HERE / "Probe.swift")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--baseline-source", type=Path)
    parser.add_argument("--baseline-has-decision", action="store_true",
                        help="Use the same decision flow in both versions, not the older missing-tool baseline")
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="decision-", dir=args.output.resolve()))
    print(directory, flush=True)
    resources = args.app.resolve() / "Contents/Resources"
    bridge = resources / "Runtime/TeXeed.Mac.Bridge"
    probe = args.probe.resolve() if args.probe else build(directory / "candidate", ROOT, resources)
    phases = {phase: trial(probe, bridge, directory / phase, phase) for phase in ("option", "feedback", "close", "icon-close", "stop")}
    pairs, controls = [], []
    if args.pairs:
        previous = args.baseline_probe.resolve() if args.baseline_probe else build(
            directory / "baseline", args.baseline_source.resolve(), resources)
        for i in range(args.pairs):
            pair, control = {}, {}
            for label in (("before", "after") if not i % 2 else ("after", "before")):
                exe = probe if label == "after" else previous
                core = bridge if label == "after" else args.baseline_bridge.resolve()
                same_capability = label == "after" or args.baseline_has_decision
                pair[label] = trial(exe, core, directory / f"{i}-{label}", "option" if same_capability else "baseline")
                control[label] = trial(exe, core, directory / f"{i}-{label}-control",
                                       "control-existing" if same_capability else "control-before")
            pairs.append(pair)
            controls.append(control)
    def paired_median(samples):
        return {key: median(p["after"][key] - p["before"][key] for p in samples)
                for key in ("elapsedMs", "netHeap", "visibleControls")} if samples else {}
    report = dict(phases=phases, layoutMaxDelta=max(compare_layout(phases).values()), pairs=pairs, pairedMedian=paired_median(pairs), plainControls=controls,
                  plainPairedMedian=paired_median(controls))
    (directory / "summary.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(report, ensure_ascii=False))


if __name__ == "__main__":
    main()
