#!/usr/bin/env python3
"""Replay grading a submitted form while an ordinary follow-up is waiting."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
from threading import Event, Thread
from time import monotonic_ns


STAMP = "2026-12-06T01:00:00Z"
DRAFT = "保留暂不发送的主草稿"
GRADE = "请批改这次练习"
SECOND = "排队第二条，只说明下一步"
GRADE_PAUSE = "表单已重新开放，请检查答案后决定是否继续排队。"
EXISTING_PAUSE = "已有一条消息发送结果未知。"
FAILURE_PAUSE = "上一轮未完成，排队已暂停。"
QUEUE_KEY = "__texeed_followups_v1"


def exercise(root, bridge, scenario, baseline, native_probe=None):
    project = root / "project"
    project.mkdir(parents=True)
    home = root / "home"
    notebooks = home / "ai/projects"
    notebooks.mkdir(parents=True)
    name = sha256(str(project).upper().encode()).hexdigest().upper() + ".json"
    notes = notebooks / name
    answer = "请写答案。\n\n{{text:answer}}"
    source = dict(Id="source", Prompt="计算 4+4。", Question="计算 4+4。", Answer=answer,
                  CreatedAt=STAMP, SentAt=STAMP, AnsweredAt=STAMP, Incomplete=False,
                  Segments=[dict(Id="source-answer", Kind="final", Text=answer, CreatedAt=STAMP)],
                  texeedFormProtocolVersion=1, texeedFormDraftV1={"text:answer": "9"})
    conversation = dict(Id="root", Title="Grade and Queue", Permission=2, Draft=DRAFT, Turns=[source])
    if scenario == "previously-paused":
        conversation[QUEUE_KEY] = dict(Version=1, Paused=True, PauseReason=EXISTING_PAUSE, Items=[])
    notes.write_text(json.dumps(dict(ActiveConversationId="root", Conversations=[conversation]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home))
    entered, release, requests = Event(), Event(), []
    usage = {}
    valid = scenario not in ("ordinary", "invalid", "failed")
    prime = int(scenario == "already-open")
    with_pending = scenario != "empty-queue"
    resume = scenario in ("direct", "queued") and not baseline

    def stored():
        return json.loads(notes.read_text())["Conversations"][0]

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            requests.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
            phase = len(requests) - 1
            if native_probe:
                (root/f"request-{phase}.json").write_text(json.dumps(requests[-1], ensure_ascii=False))
            if phase == prime:
                entered.set()
                deadline = monotonic_ns() + 12_000_000_000
                while not release.wait(0.01):
                    if native_probe and (root/"release-grade").exists():
                        break
                    if monotonic_ns() >= deadline:
                        self.send_error(400, "fixture gate timed out")
                        return
            if phase == prime and scenario == "failed":
                self.send_error(400, "fixture rejection")
                return
            reply = "收到，请继续。"
            if phase < prime or phase == prime and scenario not in ("ordinary", "failed"):
                submission = next(turn["Id"] for turn in reversed(stored()["Turns"])
                                  if any(item["TurnId"] == "source" for item in turn.get("texeedFormSubmissionsV1", [])))
                grade = dict(forms=[dict(turn="source", submission="wrong-turn" if scenario == "invalid" else submission,
                    fields={"text:answer": dict(result="incorrect", comment="请重新计算")})])
                reply = "请重新计算。\n\n```texeed-grade\n" + json.dumps(grade, ensure_ascii=False) + "\n```"
            answer_item = dict(type="message", role="assistant", content=[dict(type="output_text", text=reply)])
            event = dict(type="response.completed", response=dict(output=[answer_item]))
            data = ("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def call(command, *, track_memory=False, **params):
        request = dict(command=command, root=str(project), conversationId="root", **params)
        invocation = ["/usr/bin/time", "-l", bridge] if track_memory else [bridge]
        result = subprocess.run(invocation, input=json.dumps(request), env=env, text=True, capture_output=True,
                                timeout=24, check=True)
        if track_memory:
            reported = re.search(r"^\s*(\d+)\s+maximum resident set size$", result.stderr, re.MULTILINE)
            if reported:
                usage["peakResidentBytes"] = int(reported.group(1))
        reply = json.loads(result.stdout.splitlines()[-1])
        assert reply["ok"], (command, reply)
        return reply["result"]["conversations"][0]

    def enqueue(text):
        call("aiDraft", text=text)
        return call("aiQueue", queueAction="enqueue", text=text)["followUps"]["items"]

    def field(snapshot):
        return snapshot["turns"][0]["form"]["blocks"][0]["fields"][0]

    def set_answer(value):
        return call("aiFormUpdate", turnId="source", formEdit=dict(segmentId="source-answer",
                    type="text", id="answer", value=value))

    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        worker = Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        worker.start()
        profile = dict(Id="fixture", Name="Local grade queue fixture", BaseUrl=f"http://127.0.0.1:{server.server_port}/v1",
                       Model="fixture", ReasoningEffort="", Kind="responses")
        (home/"ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="fixture", Profiles=[profile])))
        try:
            if native_probe:
                result = subprocess.run([native_probe, project, root], env=dict(env, TEXEED_MAC_BRIDGE=str(bridge)),
                                        capture_output=True, text=True, timeout=30)
                (root/"appkit.log").write_text(result.stdout + result.stderr)
                result.check_returncode()
                assert len(requests) == 2 and stored()["Draft"] == DRAFT
                final = stored()["Turns"][-1]
                submitted = final["texeedFormSubmissionsV1"][0]["Values"]["text:answer"]
                assert final["Prompt"] == SECOND and submitted == "9"
                return dict(json.loads(result.stdout), answerAfterExplicitResume=submitted)
            with ThreadPoolExecutor(max_workers=1) as sends:
                if prime:
                    opened = call("aiSend", text=GRADE, profileId="fixture")
                    assert not field(opened)["locked"] and field(opened)["grade"] == "incorrect"
                    set_answer("")
                if scenario == "queued":
                    first, = enqueue(GRADE)
                    enqueue(SECOND)
                    call("aiDraft", text=DRAFT)
                    request = sends.submit(call, "aiDispatchQueued", queueItemId=first["id"], profileId="fixture", track_memory=True)
                else:
                    request = sends.submit(call, "aiSend", text=GRADE, profileId="fixture", track_memory=True)
                try:
                    assert entered.wait(8), "Grading request did not reach loopback"
                    if with_pending and scenario != "queued":
                        enqueue(SECOND)
                        call("aiDraft", text=DRAFT)
                    inflight = call("aiNotebook")
                    expected_items = inflight["followUps"]["items"]
                    assert [item["prompt"] for item in expected_items] == ([SECOND] if with_pending else [])
                    assert field(inflight)["locked"] == (not prime or not baseline)
                    if prime and not baseline:
                        submission, = stored()["Turns"][-1]["texeedFormSubmissionsV1"]
                        assert submission["TurnId"] == "source" and submission["Values"] == {"text:answer": ""}
                    start = monotonic_ns()
                finally:
                    release.set()
                result = request.result(timeout=16)
                settled_ms = (monotonic_ns() - start) / 1e6

            reopened = call("aiNotebook")
            assert field(reopened) == field(result) and reopened["followUps"] == result["followUps"]
            queue = reopened["followUps"]
            assert queue["items"] == expected_items
            new_grade_pause = valid and with_pending and scenario != "previously-paused" and not baseline
            reason = {
                "previously-paused": EXISTING_PAUSE,
                "failed": FAILURE_PAUSE
            }.get(scenario, GRADE_PAUSE if new_grade_pause else None)
            assert queue["paused"] == bool(reason) and queue["pauseReason"] == reason, (scenario, queue)
            assert queue["canDispatch"] == (with_pending and not reason), (scenario, queue)
            if not prime:
                assert field(reopened)["locked"] == (not valid), (scenario, field(reopened))
                assert field(reopened).get("grade") == ("incorrect" if valid else None)
            else:
                assert not field(reopened)["locked"] and field(reopened)["value"] == ""
                assert len(stored()["Turns"][0]["texeedFormGradingV1"]["Records"]) == 2
            assert reopened["draft"] == DRAFT and len(requests) == prime + 1

            submissions = []
            before_dispatch = len(requests)
            if resume or baseline and scenario in ("direct", "queued"):
                queue_id = expected_items[0]["id"]
                if resume:
                    refused = call("aiDispatchQueued", queueItemId=queue_id, profileId="fixture")
                    assert refused["followUps"] == queue and len(requests) == before_dispatch
                    set_answer("8")
                    resumed = call("aiQueue", queueAction="resume")
                    assert resumed["followUps"]["canDispatch"]
                sent = call("aiDispatchQueued", queueItemId=queue_id, profileId="fixture")
                assert len(requests) == before_dispatch + 1 and sent["followUps"]["items"] == []
                assert stored()["Turns"][-1]["Prompt"] == SECOND
                submissions = stored()["Turns"][-1]["texeedFormSubmissionsV1"]
                assert submissions[0]["Values"]["text:answer"] == ("8" if resume else "9")
                assert field(sent)["locked"] and sent["draft"] == DRAFT
            result = dict(paused=queue["paused"], reason=queue["pauseReason"], pendingCount=len(expected_items),
                          canDispatchAfterGrade=queue["canDispatch"], requestsBeforeResume=before_dispatch,
                          requestCount=len(requests), submissionAfterResume=submissions, settleMilliseconds=settled_ms, **usage)
            (root/"requests.json").write_text(json.dumps(requests, ensure_ascii=False, indent=2))
            return result
        finally:
            release.set()
            server.shutdown()
            worker.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--quick", action="store_true", help="Only replay direct and queued grading.")
    parser.add_argument("--native-probe", type=Path, help="Drive the direct grading scenario in the hidden AppKit test host.")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="practice-grade-queue-", dir=args.output.resolve()))
    print("Evidence:", run, flush=True)
    scenarios = ["direct", "queued"]
    if args.native_probe:
        scenarios = ["direct"]
    elif not args.quick:
        scenarios += ["already-open", "previously-paused", "empty-queue", "ordinary", "invalid", "failed"]
    native = args.native_probe.resolve() if args.native_probe else None
    result = {scenario: exercise(run/scenario, args.bridge.resolve(), scenario, args.before, native)
              for scenario in scenarios}
    (run/"result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print("PASS real bridge grading and queued follow-ups", flush=True)


if __name__ == "__main__":
    main()
