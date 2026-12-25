#!/usr/bin/env python3
"""Exercise the real manual unlock and queued dispatch bridge commands."""
from argparse import ArgumentParser
from base64 import b64encode
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
from tempfile import mkdtemp
from threading import Thread

HERE = Path(__file__).resolve().parent
seed_practice = runpy.run_path(str(HERE.parent / "ai_practice_unlock_native/run.py"))["seed"]
QUEUE_KEY = "__texeed_followups_v1"
REASON = "题目已解锁，请填写后决定是否继续排队。"
PREVIOUS_REASON = "已有一条消息发送结果未知。"


def queued_rows(source):
    quote = "前文 24：继续阅读。"
    claim = dict(TurnId="source", SegmentId="source-answer", Offset=0, Length=len(quote), Quote=quote,
                 TextOffset=source["Answer"].index(quote),
                 Revision=sha256(source["Answer"].encode()).hexdigest().upper())
    return [
        dict(Id="first-queued", Kind="queue", State="pending", Prompt="排队第一条",
             Entries=[dict(Id="queued-citation", Number=1, Title="已排队引文", Question="请保留引文",
                           AnswerAnchor=claim, Selected=True)], fixtureUnknown="first"),
        dict(Id="second-queued", Kind="queue", State="pending", Prompt="排队第二条",
             Entries=[dict(Id="queued-attachment", Number=1, Title="已排队附件", Question="请保留附件", Selected=True,
                           Files=[dict(Name="fixture-note.txt", MimeType="text/plain",
                                       Base64=b64encode(b"isolated attachment fixture").decode())])],
             fixtureUnknown="second"),
    ]


def seed(folder, paused=False, cached_formula=None, include_queue=True):
    project, core, store, gate = seed_practice(folder, cached_formula)
    book = json.loads(store.read_text())
    conversation = book["Conversations"][0]
    if include_queue:
        queue = dict(Version=1, Paused=paused, Items=queued_rows(conversation["Turns"][0]), fixtureUnknown="queue")
        if paused:
            queue["PauseReason"] = PREVIOUS_REASON
        conversation[QUEUE_KEY] = queue
    store.write_text(json.dumps(book, ensure_ascii=False))
    return project, core, store, gate


def preserves(original, current):
    if isinstance(original, dict):
        return all(key in current and preserves(value, current[key]) for key, value in original.items())
    if isinstance(original, list):
        return len(original) == len(current) and all(preserves(left, right) for left, right in zip(original, current))
    return original == current


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.server.requests.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        item = dict(type="message", role="assistant", content=[dict(type="output_text", text="回环夹具。")])
        event = dict(type="response.completed", response=dict(output=[item]))
        payload = ("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def exercise(folder, bridge):
    project, core, store, _ = seed(folder)
    initial = json.loads(store.read_text())["Conversations"][0]
    env = dict(os.environ, TEXEED_HOME=str(core))

    def call(command, home=project, environment=env, **parameters):
        request = dict(command=command, root=str(home), conversationId="root", **parameters)
        result = subprocess.run([bridge], input=json.dumps(request), env=environment, capture_output=True, text=True, timeout=12)
        if result.returncode:
            raise RuntimeError(result.stderr + result.stdout)
        response = json.loads(result.stdout.splitlines()[-1])
        assert response["ok"], response
        return response["result"]["conversations"][0]

    def stored(path=store):
        return json.loads(path.read_text())["Conversations"][0]

    def locked(snapshot):
        return snapshot["turns"][0]["form"]["blocks"][0]["fields"][0]["locked"]

    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        server.requests = []
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            (core / "ai/mac-profiles.json").write_text(json.dumps(dict(ActiveProfileId="fixture", Profiles=[
                dict(Id="fixture", Name="Local queue fixture", Kind="responses", Model="fixture", ReasoningEffort="",
                     BaseUrl=f"http://127.0.0.1:{server.server_port}/v1")])))
            before = call("aiNotebook")
            assert before["followUps"]["canDispatch"] and locked(before)
            unlocked = call("aiFormUnlock", turnId="source")
            pause = unlocked["followUps"]
            assert pause["paused"] and not pause["canDispatch"] and pause["pauseReason"] == REASON, pause
            assert not locked(unlocked)
            durable = stored()
            original = initial[QUEUE_KEY]
            saved = durable[QUEUE_KEY]
            assert saved["Paused"] and saved["PauseReason"] == REASON and saved["fixtureUnknown"] == original["fixtureUnknown"]
            assert preserves(original["Items"], saved["Items"])
            assert durable["Draft"] == "保留原稿"
            assert durable["Turns"][1]["texeedFormSubmissionsV1"] == initial["Turns"][1]["texeedFormSubmissionsV1"]
            blocked = call("aiDispatchQueued", queueItemId="first-queued", profileId="fixture")
            assert blocked["followUps"] == pause and not server.requests
            assert stored() == durable
            recovered = call("aiQueue", queueAction="recover")
            assert recovered["followUps"] == pause and not locked(recovered)
            call("aiFormUpdate", turnId="source",
                 formEdit=dict(segmentId="source-answer", type="text", id="first", value="确认后再发送"))
            resumed = call("aiQueue", queueAction="resume")
            assert resumed["followUps"]["canDispatch"] and not server.requests
            first = call("aiDispatchQueued", queueItemId="first-queued", profileId="fixture")
            assert len(server.requests) == 1
            assert [row["id"] for row in first["followUps"]["items"]] == ["second-queued"]
            second = call("aiDispatchQueued", queueItemId="second-queued", profileId="fixture")
            assert len(server.requests) == 2 and second["followUps"]["items"] == []
            final = stored()
            first_turn, second_turn = final["Turns"][-2:]
            assert [first_turn["Prompt"], second_turn["Prompt"]] == ["排队第一条", "排队第二条"]
            assert first_turn["texeedFormSubmissionsV1"][0]["Values"]["text:first"] == "确认后再发送"
            assert [entry["AnswerAnchor"]["Quote"] for entry in first_turn["SentAnnotations"]] == ["前文 24：继续阅读。"]
            files = second_turn["SentAnnotations"][0]["Files"]
            assert files[0]["Name"] == "fixture-note.txt" and final["Draft"] == "保留原稿"
            assert files[0]["Base64"] == original["Items"][1]["Entries"][0]["Files"][0]["Base64"]

            previous_project, previous_core, previous_store, _ = seed(folder / "already-paused", paused=True)
            prior = call("aiFormUnlock", home=previous_project, environment=dict(env, TEXEED_HOME=str(previous_core)),
                         turnId="source")
            assert prior["followUps"]["pauseReason"] == PREVIOUS_REASON
            assert stored(previous_store)[QUEUE_KEY]["PauseReason"] == PREVIOUS_REASON and not locked(prior)
            plain_project, plain_core, plain_store, _ = seed(folder / "empty", include_queue=False)
            plain = call("aiFormUnlock", home=plain_project, environment=dict(env, TEXEED_HOME=str(plain_core)), turnId="source")
            assert not plain["followUps"]["paused"] and QUEUE_KEY not in stored(plain_store) and not locked(plain)
            return dict(pausedAfterUnlock=pause, preservedQueueOnReopen=recovered["followUps"] == pause,
                        requestsBeforeResume=0, submittedAfterResume=[first_turn["Prompt"], second_turn["Prompt"]],
                        submittedAnswer="确认后再发送", preservedQueueMedia=True, preservedComposerDraft=True,
                        preservedExistingPauseReason=PREVIOUS_REASON, emptyQueueHasNoPause=True)
        finally:
            server.shutdown()
            thread.join()


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(mkdtemp(prefix="unlock-queue-", dir=args.output.resolve()))
    print("Evidence:", work, flush=True)
    result = exercise(work, args.bridge.resolve())
    (work / "bridge-functional.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
