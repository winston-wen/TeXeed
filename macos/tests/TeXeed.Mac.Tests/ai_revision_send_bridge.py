#!/usr/bin/env python3
"""Exercise answer revision through ordinary sending, attachments and form continuation."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
from statistics import median
import runpy
import subprocess
from threading import Thread
from time import monotonic, sleep


FORMULA = r"$$x=1\label{a}\tag{1}$$"
ORIGINAL = "这句话只说明约定的范围。"
BOUND = "把这个式子改为 x=2。"
DISCUSS = "只解释这句话，不要修改。"
PROMPT = "请改写第 1 轮：把公式改为 x=2，保留这句正文。"
RECEIPT = r"已写回第 1 轮的公式 \eqref{1:a}。这句正文限定了约定的适用范围。"
RELATED = r"沿用公式 \eqref{1:a}，因此 $x=1$。"
MANUAL = " 先保存这句手动整理。"
VIEWPORT_PARAGRAPHS = "\n\n".join(f"后文的第 {number} 段。" for number in range(1, 46))


def revision_growth(turn):
    return [f"第 {turn} 轮新增的第 {number} 段。" for number in range(1, 15)]


def exercise(bridge, folder, scenario, probe=None, baseline=False, attachment_baseline=False):
    project = folder / "project"
    project.mkdir(parents=True)
    home = folder / "store"
    local_home = folder / "home"
    local_home.mkdir()
    path = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    path.parent.mkdir(parents=True)
    env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(local_home), TEXEED_MAC_BRIDGE=str(bridge))
    if attachment_baseline:
        env["TEXEED_RECORD_ATTACHMENT_INTERACTION"] = "1"
    source = f"{ORIGINAL}\n\n{FORMULA}"
    at = "2026-12-06T00:00:00Z"
    original = {"Id": "a1", "Question": "定义是什么？", "Answer": source, "CreatedAt": at, "SentAt": at, "AnsweredAt": at,
                "Segments": [{"Id": "a1-answer", "Kind": "final", "Text": source, "CreatedAt": at}]}
    initial = [original]
    if scenario in ("related", "viewport"):
        initial.append({**original, "Id": "a2", "Answer": RELATED, "EquationReferenceTurns": {"1:a": "a1"},
                        "Segments": [{"Id": "a2-answer", "Kind": "final", "Text": RELATED, "CreatedAt": at}]})
    if scenario == "viewport":
        initial.append({**original, "Id": "a3", "Question": "后文校对", "Answer": VIEWPORT_PARAGRAPHS,
                        "Segments": [{"Id": "a3-answer", "Kind": "final", "Text": VIEWPORT_PARAGRAPHS, "CreatedAt": at}]})
    path.write_text(json.dumps({"ActiveConversationId": "root", "Conversations": [
        {"Id": "root", "Title": "改稿发送", "Permission": 1 if scenario == "approval" else 0,
         "Turns": initial, "Draft": PROMPT if scenario != "clarify" else BOUND}]}))

    def call(command, **fields):
        request = {"command": command, "root": str(project), "conversationId": "root", **fields}
        result = subprocess.run([bridge], input=json.dumps(request, ensure_ascii=False), text=True, capture_output=True, env=env, timeout=40)
        return json.loads(result.stdout.splitlines()[-1])

    def require(command, **fields):
        reply = call(command, **fields)
        assert reply["ok"], (command, reply)
        return reply["result"]

    def stored():
        return json.loads(path.read_text())["Conversations"][0]

    if scenario in ("mixed", "clarify"):
        segment = require("aiNotebook")["conversations"][0]["turns"][0]["segments"][0]
        for quote, text in [(FORMULA, BOUND), (ORIGINAL, DISCUSS)]:
            require("aiAnnotationAdd", text=text, annotation={"kind": "answer", "answer": {
                "turnId": "a1", "segmentId": segment["id"], "revision": segment["revision"],
                "offset": segment["text"].index(quote), "length": len(quote), "quote": quote}})
    if scenario in ("mixed", "files"):
        upload = project / "local-upload.txt"
        link = project / "local-reference.txt"
        upload.write_text("UPLOAD_SNAPSHOT_WHITE_HERON")
        link.write_text("PATH_OLD")
        for kind, filename in [("upload", upload), ("reference", link)]:
            require("aiAttachmentAdd", attachments=[{"kind": kind, "path": str(filename)}])
        upload.write_text("UPLOAD_DISK_REPLACEMENT")
        link.write_text("PATH_DISK_CURRENT_GINKGO")
    if scenario == "manual":
        draft = require("aiRevision", turnId="a1")
        row = draft["rows"][0]
        require("aiRevisionDraft", turnId="a1", revisionVersion=draft["version"], revisionChanges=[{
            "row": row["id"], "position": "replace", "paragraphs": [{"level": 0, "parts": [
                {"kind": "text", "value": ORIGINAL + MANUAL}]}]}])

    requests = []
    errors = []
    checkpoints = []
    resume = False
    sent_count = {"mixed": 4, "files": 2, "clarify": 2}.get(scenario, 0)

    def function(name, args):
        call_id = f"fixture-{len(requests)}"
        return {"type": "function_call", "name": name, "id": call_id, "call_id": call_id, "arguments": json.dumps(args)}

    def text(answer):
        return {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": answer}]}

    def wait_for_probe(stage="model"):
        if not probe:
            return
        (project / f"{stage}-entered").touch()
        expires = monotonic() + 10
        while not (project / f"{stage}-release").exists() and monotonic() < expires:
            sleep(0.03)
        assert (project / f"{stage}-release").exists(), f"AppKit did not observe {stage}"

    def changes_for(target, preserve_parts=False):
        row, = [item for item in target["rows"] if "x=1" in json.dumps(item)]
        if not preserve_parts:
            parts = [{"kind": "text", "value": FORMULA.replace("x=1", "x=2")}]
            parts.extend({"kind": "keep", "value": part["value"]} for part in row["parts"] if part["kind"] == "keep")
        else:
            parts = [{"kind": part["kind"], "value": part["value"].replace("x=1", "x=2") if part["kind"] == "text" else part["value"]}
                     for part in row["parts"]]
        changes = [{"row": row["id"], "position": "replace", "paragraphs": [{"level": 0, "parts": parts}]}]
        if scenario == "viewport":
            changes.append({"row": row["id"], "position": "after", "paragraphs": [
                {"level": 0, "parts": [{"kind": "text", "value": paragraph}]}
                for paragraph in revision_growth(target["turn"])]})
        return {"target": target["target"], "version": target["version"], "changes": changes}

    def baseline_reply(data):
        target = json.loads(data["input"][0]["content"])
        assert target["target"] == "a1" and target["instruction"] == PROMPT, target
        conversation = stored()
        assert len(conversation["Turns"]) == (2 if scenario == "mixed" else 1), conversation
        assert len(conversation["Entries"]) == (2 if scenario == "mixed" else sent_count), conversation
        wait_for_probe()
        answer = {**changes_for(target), "clarification": None}
        if scenario == "mixed":
            answer["discussion"] = "这句正文限定了约定的适用范围。"
        return text(json.dumps(answer, ensure_ascii=False))

    def tool_reply(data):
        conversation = stored()
        pending = conversation["Turns"][-1]
        assert len(conversation["Turns"]) == len(initial) + 1 and pending["Incomplete"] and len(pending["SentAnnotations"]) == sent_count, conversation
        assert pending["RevisionRequest"]["TargetTurnId"] == "a1" and not conversation["Entries"], conversation
        histories = [part for part in data["input"] if part.get("type") == "function_call_output"]
        assert any(tool.get("name") == "revision" for tool in data["tools"]), data
        if not histories:
            checkpoints.append(pending["Id"])
            assert conversation["Draft"] == "", conversation
            serialized = json.dumps(data["input"], ensure_ascii=False)
            if scenario in ("mixed", "files"):
                assert "UPLOAD_SNAPSHOT_WHITE_HERON" in serialized and "PATH_DISK_CURRENT_GINKGO" in serialized, data
                assert "UPLOAD_DISK_REPLACEMENT" not in serialized and "PATH_OLD" not in serialized, data
            if scenario in ("mixed", "clarify"):
                assert BOUND in serialized and DISCUSS in serialized, data
            if resume:
                assert json.dumps("确认改为二")[1:-1] in serialized.replace("\\\\", "\\").lower(), data["input"]
            if scenario == "manual":
                assert MANUAL in serialized and [item["Author"] for item in conversation["Turns"][0]["RevisionHistory"]] == ["ai", "user"]
            wait_for_probe()
            reply = function("await_revision_reply", {}) if scenario == "clarify" and not resume else function(
                "read_answer_revision", {"start_row": 0, "max_rows": 10})
        elif scenario == "clarify" and not resume:
            reply = text("公式应改成什么？\n\n{{textarea:clarification}}")
        elif len(histories) == 1:
            target = json.loads(histories[0]["output"])
            instruction, = target["task_history"]
            annotations = instruction["annotations"]
            assert [item["instruction"] for item in annotations] == ([BOUND] if scenario in ("mixed", "clarify") else []), target
            if resume:
                assert any("确认改为二" in values.values() for values in instruction["replies"]), target
            reply = function("apply_answer_revision", changes_for(target))
        elif scenario in ("related", "viewport") and len(histories) == 2:
            assert '"target":"a2"' in histories[-1]["output"], histories
            if scenario == "viewport":
                wait_for_probe("primary")
            reply = function("read_related_answer_revision", {"target": "a2", "start_row": 0, "max_rows": 10})
        elif scenario in ("related", "viewport") and len(histories) == 3:
            reply = function("apply_answer_revision", changes_for(json.loads(histories[-1]["output"]), preserve_parts=True))
        else:
            number = 2 if scenario in ("related", "viewport") else 1
            assert f"已保存到第 {number} 轮" in histories[-1]["output"], histories
            if scenario == "viewport":
                wait_for_probe("related")
            reply = text(RECEIPT)
        return reply

    class Model(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            try:
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                requests.append(data)
                reply = baseline_reply(data) if baseline else tool_reply(data)
                event = {"type": "response.completed", "response": {"id": f"response-{len(requests)}", "status": "completed", "output": [reply]}}
                payload = ("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
            except (AssertionError, ValueError, KeyError) as error:
                errors.append(repr(error))
                self.send_error(422)

    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            require("aiConfigure", aiProfile={"id": "loopback", "name": "Mock", "baseUrl": f"http://127.0.0.1:{server.server_port}/v1",
                    "model": "fixture", "reasoningEffort": "", "kind": "responses"}, activateProfile=True)
            if scenario == "files":
                blocked = call("aiSend", text="", profileId="loopback")
                assert not blocked["ok"] and len(stored()["Entries"]) == sent_count and not requests, blocked
            if probe:
                command = [probe, project, scenario, PROMPT, *(["--baseline"] if baseline else [])]
                def native(*extra):
                    result = subprocess.run([*command, *extra], env=env, capture_output=True, text=True, timeout=35)
                    (folder / ("reopen.log" if extra else "native.log")).write_text(result.stdout + result.stderr)
                    assert result.returncode == 0, (result.stdout, result.stderr)
                    return json.loads(result.stdout)
                native_result = native()
                if not baseline:
                    native_result.update(native("--reopen"))
            else:
                value = require("aiSend", text=PROMPT if scenario != "clarify" else BOUND, profileId="loopback")
            assert not errors, errors
            if scenario == "clarify":
                waiting = value["conversations"][0]["turns"][-1]
                assert waiting["endReason"] == "input"
                resume = True
                block = waiting["form"]["blocks"][-1]
                field = block["fields"][0]
                assert waiting["form"]["state"] == "waiting"
                require("aiFormUpdate", turnId=waiting["id"], formEdit={"id": field["id"], "segmentId": block["segmentId"],
                        "type": field["type"], "value": "确认改为二"})
                require("aiFormConfirm", turnId=waiting["id"], profileId="loopback")
                assert not errors and checkpoints[0] == checkpoints[-1], (errors, checkpoints)
        finally:
            server.shutdown()
            thread.join()
            (folder / "requests.json").write_text(json.dumps(requests, ensure_ascii=False, indent=2))
    turns = stored()["Turns"]
    latest = f"{ORIGINAL}{MANUAL if scenario == 'manual' else ''}\n\n{FORMULA.replace('x=1', 'x=2')}"
    if scenario == "viewport":
        latest += "\n\n" + "\n\n".join(revision_growth(1))
    assert turns[0]["Answer"] == latest, turns[0]
    assert [item["Author"] for item in turns[0]["RevisionHistory"]] == (["ai", "user", "ai"] if scenario == "manual" else ["ai", "ai"])
    if baseline:
        assert len(turns) == (2 if scenario == "mixed" else 1)
        assert len(stored()["Entries"]) == (2 if scenario == "mixed" else sent_count)
        return {"requests": len(requests), "oneReceipt": len(turns) == 2, "externalModelRequests": 0, **native_result}
    if scenario in ("related", "viewport"):
        affected = RELATED.replace("x=1", "x=2")
        if scenario == "viewport":
            affected += "\n\n" + "\n\n".join(revision_growth(2))
            assert turns[2]["Answer"] == VIEWPORT_PARAGRAPHS and not turns[2].get("RevisionHistory")
        assert turns[1]["Answer"] == affected and turns[1]["RevisionHistory"][-1]["Author"] == "ai"
    assert len(turns) == len(initial) + 1 and RECEIPT in turns[-1]["Answer"] and not turns[-1].get("RevisionHistory"), turns[-1]
    reopened = require("aiNotebook")["conversations"][0]["turns"][-1]
    assert not reopened["incomplete"] and len(reopened.get("attachmentNames", [])) == (2 if scenario in ("mixed", "files") else 0)
    return {"requests": len(requests), "sentEntries": sent_count, "oneReceipt": True, "externalModelRequests": 0,
            **(native_result if probe else {})}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--scenario", choices=("typed", "mixed", "files", "clarify", "related", "manual", "approval", "viewport"), action="append")
    parser.add_argument("--resources", type=Path, help="Build and run the AppKit probe using these bundle resources")
    parser.add_argument("--probe", type=Path, help="Reuse an already built AppKit probe")
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    parser.add_argument("--paired-attachment-preview", action="store_true", help="Compare the inline attachment preview with build 228")
    args = parser.parse_args()
    probe = args.probe.resolve() if args.probe else None
    if args.resources:
        here = Path(__file__).resolve().parent
        helpers = runpy.run_path(str(here / "ai_related_revision_native/run.py"))
        probe = helpers["build"](helpers["ROOT"], args.output.resolve(), args.resources.resolve(),
                                 probe_source=here / "ai_revision_send_native/Probe.swift")
    candidate = args.bridge.resolve()
    output = args.output.resolve()
    scenarios = args.scenario or (("files",) if args.paired_attachment_preview else
        ("typed", "mixed", "files", "clarify", "related", "manual", *(("approval", "viewport") if probe else ())))
    if args.baseline_bridge:
        assert probe and args.baseline_probe and "clarify" not in scenarios
        paired = {}
        configs = [("baseline", args.baseline_bridge.resolve(), args.baseline_probe.resolve(), True), ("candidate", candidate, probe, False)]
        for name in scenarios:
            samples = []
            for count in range(args.pairs + 2):
                order = configs if count % 2 == 0 else reversed(configs)
                sample = {label: exercise(bridge, output / name / f"{count}-{label}", name, binary,
                                          baseline and not args.paired_attachment_preview,
                                          baseline and args.paired_attachment_preview)
                          for label, bridge, binary, baseline in order}
                if count >= 2:
                    samples.append(sample)
                print(f"{name} pair {count + 1}/{args.pairs + 2}", flush=True)
            if args.paired_attachment_preview:
                samples = [{label: run["attachment"] for label, run in row.items()} for row in samples]
                keys = ("mountMs", "settledMs", "netHeap", "visibleControls", "receiptShift", "lastLinkShift")
            else:
                keys = ("waitingMs", "elapsedMs", "waitingControls", "visibleControls", "waitingNetHeap", "settledNetHeap")
            paired[name] = {"pairs": samples, "medians": {key: {
                "baseline": median(row["baseline"][key] for row in samples),
                "candidate": median(row["candidate"][key] for row in samples),
                "delta": median(row["candidate"][key] - row["baseline"][key] for row in samples)
            } for key in keys}}
        (output / "paired.json").write_text(json.dumps(paired, ensure_ascii=False, indent=2))
    else:
        print(json.dumps({name: exercise(candidate, output / name, name, probe if name in ("typed", "mixed", "files", "approval", "viewport") else None)
                          for name in scenarios}, ensure_ascii=False))
