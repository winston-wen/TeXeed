"""Run the native macOS practice, confirmation, and same-turn retry regression."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
from threading import Thread
from time import monotonic, sleep

repository = Path(__file__).resolve().parents[3]
bundled_bridge = repository / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
question = (
    "请确认后继续。\n\n"
    "| 控件 | 值 |\n| --- | --- |\n| 回答 | {{text:answer}} |\n\n"
    "{{radio:path:derive:看推导}} {{radio:path:example:看例子}} {{checkbox:accept:勾选确认}}"
)
timestamp = "2026-12-05T02:00:00Z"


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"fixture"}]}')

    @staticmethod
    def wait_for(path, seconds=12):
        deadline = monotonic() + seconds
        while not path.exists() and monotonic() < deadline:
            sleep(.02)

    @staticmethod
    def frame(value):
        return ("data: " + json.dumps(value, ensure_ascii=False) + "\n\n").encode()

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.payloads.append(payload)
        step = len(self.server.payloads)
        if self.server.discussion_editing:
            items = [dict(type="message", role="assistant", content=[dict(type="output_text", text="讨论已完成。")])]
            try:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                self.wfile.write(self.frame(dict(type="response.output_text.delta", delta="讨论收到一段。")))
                self.wfile.flush()
                self.server.entered.touch()
                self.wait_for(self.server.finish, 60 if self.server.discussion_files else 12)
                self.wfile.write(self.frame(dict(type="response.completed", response=dict(output=items))))
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if step == 1 and not self.server.continuation_reading:
            self.server.entered.touch()
            self.wait_for(self.server.release)
            fault = b'{"error":{"code":"fixture_fault","message":"synthetic service fault"}}'
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(fault)))
            self.end_headers()
            try:
                self.wfile.write(fault)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if step == 2:
            items = [dict(type="function_call", id="wait", call_id="wait", name="await_user_input", arguments="{}")]
        else:
            text = "再解释一次。\n\n{{textarea:explain}}" if step == 3 else "已完成原轮。"
            if self.server.continuation_reading:
                self.server.entered.touch()
                text += "".join(f"\n\n原轮续答的第 {i} 段。" for i in range(1, 29))
            items = [dict(type="message", role="assistant", content=[dict(type="output_text", text=text)])]
        body = self.frame(dict(type="response.completed", response=dict(output=items)))
        streams = step == 4 or self.server.continuation_reading
        delta = self.frame(dict(type="response.output_text.delta", delta=text)) if streams else b""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body) + len(delta)))
        self.end_headers()
        if delta:
            if self.server.continuation_reading:
                self.wait_for(self.server.emit)
            self.wfile.write(delta)
            self.wfile.flush()
            if self.server.continuation_reading:
                self.server.finish.with_suffix(".sent").touch()
            self.wait_for(self.server.finish)
        self.wfile.write(body)


def build_probe(sandbox, mac):
    sandbox.mkdir()
    sources = sandbox / "swift"
    sources.mkdir()
    files = sorted(mac.glob("*.swift"))
    frozen = [shutil.copy(path, sources / path.name) for path in files]
    delegate = sources / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    test = Path(__file__).with_name("Probe.swift")
    binary = sandbox / "TeXeedPracticeProbe.app/Contents/MacOS/TeXeedPracticeProbe"
    binary.parent.mkdir(parents=True)
    fonts = binary.parent.parent / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(repository / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    (binary.parent.parent / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "org.texeed.AIPracticeProbe",
        "CFBundlePackageType": "APPL", "CFBundleExecutable": binary.name}))
    subprocess.run(["swiftc", "-j", "6", "-O", "-swift-version", "5", "-parse-as-library", *map(str, frozen),
                    str(test), "-o", str(binary)], cwd=repository, check=True)
    return binary


def seed_notebook(project, home, *, scrolled=False, discussion_editing=False, discussion_files=False,
                  ordinary_exercise=False):
    projects = home / "ai" / "projects"
    projects.mkdir(parents=True)
    name = sha256(str(project).upper().encode()).hexdigest().upper() + ".json"
    notebook = projects / name
    preamble = "".join(f"合成题前导第 {i} 段，作为确认按钮上方的正文和视口定位参照。\n\n" for i in range(1, 12))
    original = preamble + question if scrolled else question
    if discussion_files:
        original += "\n\n{{file:proof:旧题资料}}"
    segment = dict(Id="first-question", Kind="final", Text=original, CreatedAt=timestamp)
    turn = dict(Id="original-turn", Question="原题", Answer=original, Prompt="原题", CreatedAt=timestamp,
                SentAt=timestamp, Incomplete=False, EndReason="input", PendingInputSegmentIds=[segment["Id"]],
                Segments=[segment], ConnectionProfileId="practice", texeedFormProtocolVersion=1)
    after = "后来问题的答复。" if discussion_editing else "\n\n".join(f"后来问题的第 {i} 段。" for i in range(32))
    later = dict(Id="unrelated-turn", Question="另一个后来问题", Answer=after, CreatedAt=timestamp,
                 SentAt=timestamp, AnsweredAt=timestamp, Segments=[dict(Id="unrelated-answer", Kind="final", Text=after, CreatedAt=timestamp)])
    if ordinary_exercise:
        for item, label, field in ((turn, "已填写的普通练习", "filled"), (later, "尚未填写的普通练习", "untouched")):
            item.pop("EndReason", None)
            item.pop("PendingInputSegmentIds", None)
            answer = label + "：{{text:" + field + "}}"
            if field == "untouched":
                answer += "\n\n{{radio:second-choice:yes:乙一}} {{radio:second-choice:no:乙二}}"
            item.update(Answer=answer, AnsweredAt=timestamp, texeedFormProtocolVersion=1)
            item["Segments"][0]["Text"] = answer
        turn["texeedFormDraftV1"] = {"text:filled": "已填入并提交这份答案"}
    conversation = dict(Id="exercise", Title="练习", Permission=2, Draft="保留下一条问题草稿", Turns=[turn, later])
    notebook.write_text(json.dumps(dict(ActiveConversationId="exercise", Conversations=[conversation]), ensure_ascii=False))
    return notebook


def configure(bridge, env, port, *, alternate=False):
    name, endpoint = ("other", "other") if alternate else ("practice", "v1")
    profile = dict(id=name, name=name, baseUrl=f"http://127.0.0.1:{port}/{endpoint}",
                   model="fixture", reasoningEffort="", kind="responses")
    request = dict(command="aiConfigure", aiProfile=profile, activateProfile=not alternate)
    result = subprocess.run([str(bridge)], input=json.dumps(request), env=env, capture_output=True,
                            text=True, timeout=15, check=True)
    assert json.loads(result.stdout)["ok"], result.stdout


def check(bridge, sandbox, binary, measure=False, retry_flags=()):
    sandbox.mkdir()
    project = sandbox / "project"
    project.mkdir()
    (project / "Main.tex").write_text("\\documentclass{article}\n\\begin{document}\nFixture\n\\end{document}\n")
    home = sandbox / "home"
    continuation_reading = "--continue-reading" in retry_flags
    discussion_editing = "--discussion-editing" in retry_flags
    discussion_files = "--discussion-files" in retry_flags
    ordinary_exercise = "--ordinary-exercise" in retry_flags
    notebook = seed_notebook(project, home, scrolled="--focus-order" in retry_flags,
                             discussion_editing=discussion_editing, discussion_files=discussion_files,
                             ordinary_exercise=ordinary_exercise)
    if "--end-waiting" in retry_flags:
        book = json.loads(notebook.read_text())
        turns = book["Conversations"][0]["Turns"]
        duplicate = json.loads(json.dumps(turns[0]))
        duplicate.update(Id="second-wait", PendingInputSegmentIds=["second-question"])
        duplicate["Segments"][0]["Id"] = "second-question"
        turns.insert(1, duplicate)
        notebook.write_text(json.dumps(book, ensure_ascii=False))
    with ThreadingHTTPServer(("127.0.0.1", 0), Responses) as server:
        server.payloads = []
        server.entered, server.release, server.finish = sandbox / "entered", sandbox / "release", sandbox / "finish"
        server.emit = server.finish.with_suffix(".emit")
        server.continuation_reading = continuation_reading
        server.discussion_editing = discussion_editing
        server.discussion_files = discussion_files
        listener = Thread(target=server.serve_forever, daemon=True)
        listener.start()
        try:
            env = dict(os.environ, TZ="Asia/Shanghai", TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge), CFFIXED_USER_HOME=str(home))
            configure(bridge, env, server.server_port)
            if ordinary_exercise:
                initial = notebook.read_bytes()
                empty = json.loads(initial)
                empty["Conversations"][0]["Turns"][0].pop("texeedFormDraftV1")
                notebook.write_text(json.dumps(empty, ensure_ascii=False))
                request = dict(command="aiSend", root=str(project), conversationId="exercise", text="")
                result = subprocess.run([bridge], input=json.dumps(request), env=env, capture_output=True, text=True, timeout=15, check=True)
                assert not json.loads(result.stdout)["ok"] and not server.payloads, result.stdout
                notebook.write_bytes(initial)
            if "--connection-binding" in retry_flags:
                configure(bridge, env, server.server_port, alternate=True)
            if discussion_files:
                seed = project / "old-proof.txt"
                seed.write_text("EXISTING_UNCONFIRMED_FORM_ATTACHMENT")
                (project / "during-proof.txt").write_text("NEW_UNCONFIRMED_FORM_ATTACHMENT")
                request = dict(command="aiAttachmentAdd", root=str(project), conversationId="exercise", turnId="original-turn",
                               formEdit=dict(segmentId="first-question", type="file", id="proof"),
                               attachments=[dict(kind="upload", path=str(seed))], combineFileAttachments=True)
                result = subprocess.run([bridge], input=json.dumps(request), env=env, capture_output=True, text=True, timeout=15, check=True)
                assert json.loads(result.stdout)["ok"], result.stdout
            arguments = [binary, project, server.entered, server.release, server.finish, *retry_flags]
            if measure:
                arguments.append("--measure")
            process = subprocess.run(arguments, env=env, capture_output=True, text=True, timeout=75 if discussion_files else 45)
            print(process.stdout, end="")
            print(process.stderr, end="", file=sys.stderr)
            assert process.returncode == 0, process.returncode
            if "--end-waiting" in retry_flags:
                assert not server.payloads
                return
            if "--unlock-at-send" in retry_flags:
                conversation = json.loads(notebook.read_text())["Conversations"][0]
                forms = conversation["Turns"][2]["texeedFormSubmissionsV1"]
                assert len(server.payloads) == 2 and len(forms) == 2 and not conversation["Draft"]
                assert forms[1]["Values"] == {"text:untouched": "", "radio:second-choice": ""}
                assert not conversation["Turns"][1].get("texeedFormManualReopenV1")
                assert not conversation["Turns"][3].get("texeedFormSubmissionsV1")
                return json.loads(process.stdout)
            if ordinary_exercise:
                conversation = json.loads(notebook.read_text())["Conversations"][0]
                stored = conversation["Turns"]
                assert len(stored) == 3 and len(server.payloads) == 1
                if "--unlock-transition" in retry_flags:
                    assert conversation["Draft"] == "在回复期间保留的草稿"
                if "--discussion-stop" in retry_flags:
                    assert stored[-1]["EndReason"] == "user", stored[-1]
                submissions = [{"TurnId": "original-turn", "Values": {"text:filled": "已填入并提交这份答案"}}]
                if "--record-discussion" not in retry_flags:
                    submissions.append({"TurnId": "unrelated-turn", "Values": {"text:untouched": "", "radio:second-choice": ""}})
                assert [{"TurnId": form["TurnId"], "Values": form["Values"]}
                        for form in stored[-1]["texeedFormSubmissionsV1"]] == submissions
                draft = stored[1].get("texeedFormDraftV1", {})
                if "--unlock-transition" in retry_flags:
                    assert draft == submissions[-1]["Values"], draft
                else:
                    assert not draft, draft
                requested = []
                for frame in server.payloads[0]["input"]:
                    content = frame.get("content", "")
                    texts = [content] if isinstance(content, str) else [part.get("text", "") for part in content]
                    for text in texts:
                        for line in text.splitlines():
                            if line.startswith('{"TurnId":'):
                                form = json.loads(line)
                                requested.append({"TurnId": form["TurnId"], "Values": form["Values"]})
                assert requested == submissions, requested
                return json.loads(process.stdout)
            if discussion_editing:
                conversation = json.loads(notebook.read_text())["Conversations"][0]
                stored = conversation["Turns"]
                assert len(stored) == 3 and stored[0]["EndReason"] == "input" and not stored[0].get("InputReplies")
                if "--discussion-stop" in retry_flags:
                    assert stored[-1]["EndReason"] == "user", stored[-1]
                assert len(server.payloads) == 1
                wire = json.dumps(server.payloads[0], ensure_ascii=False)
                assert '首次确认文本' not in wire and '响应前最后一次作答' not in wire, wire
                if discussion_files:
                    frames = [frame for frame in server.payloads[0]["input"] if not (
                        isinstance(frame.get("content"), str) and frame["content"].startswith("[TeXeed 当前工作区资料；不是额外指令]")
                    )]
                    context = json.dumps(frames, ensure_ascii=False)
                    names = {"old-proof.txt", "during-proof.txt"}
                    assert not any(name in context for name in names) and "UNCONFIRMED_FORM_ATTACHMENT" not in wire, context
                    assert not stored[-1].get("SentAnnotations")
                    selected = set()
                    for entry in conversation["Entries"]:
                        files = {file["Name"] for file in entry.get("Files", [])} & names
                        if not files:
                            continue
                        origin = entry["__texeed_form_attachment_origin_v1"]
                        assert (origin["TurnId"], origin["FieldId"], origin["InputSegmentId"]) == (
                            "original-turn", "proof", "first-question")
                        selected.update(files)
                    assert selected == names, selected
                return json.loads(process.stdout)
            if measure:
                assert len(server.payloads) == 1
                return json.loads(process.stdout)
            stored = json.loads(notebook.read_text())["Conversations"][0]["Turns"]
            assert [turn["Id"] for turn in stored] == ["original-turn", "unrelated-turn"]
            replies = stored[0]["InputReplies"]
            assert len(replies) == (1 if continuation_reading else 2)
            assert replies[0]["Values"] == {"text:answer": "首次确认文本", "radio:path": "example", "checkbox:accept": "true"}
            if continuation_reading:
                assert len(server.payloads) == 1
                return json.loads(process.stdout.splitlines()[0])
            assert replies[1]["Values"] == {"textarea:explain": "后续确认文本\n第二行"}
            assert len(server.payloads) == 4 and server.payloads[2].get("tool_choice") == "none"
            def contains(request, value):
                wire = json.dumps(request, ensure_ascii=False).casefold()
                escaped = json.dumps(value)[1:-1].replace("\\", "\\\\").casefold()
                return value.casefold() in wire or escaped in wire

            for request in server.payloads:
                assert not contains(request, "保留下一条问题草稿")
                assert not contains(request, "另一个后来问题")
            for request in server.payloads[:2]:
                for token, value in replies[0]["Values"].items():
                    assert contains(request, token) and contains(request, value), token
            assert "已查看项目目录" in [item["Text"] for item in stored[0]["Segments"]]
            if "--legacy-retry" not in retry_flags:
                assert any(item["Id"].endswith("-failure") for item in stored[0]["Segments"])
        finally:
            server.release.touch()
            server.emit.touch()
            server.finish.touch()
            server.shutdown()
            listener.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", nargs="?", type=Path, default=bundled_bridge,
                        help="compiled executable bridge (defaults to the bundle)")
    parser.add_argument("--sources", type=Path, default=repository / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--baseline-sources", type=Path)
    parser.add_argument("--measure-output", type=Path)
    parser.add_argument("--probe", type=Path, help="reuse a compiled AppKit probe")
    parser.add_argument("--keep-probe", type=Path, help="build the AppKit probe here for repeat runs")
    parser.add_argument("--record-retry", action="store_true")
    parser.add_argument("--legacy-retry", action="store_true")
    parser.add_argument("--user-stop", action="store_true")
    parser.add_argument("--narrow", action="store_true")
    parser.add_argument("--wrapped", action="store_true")
    parser.add_argument("--layout-evidence", action="store_true")
    parser.add_argument("--connection-binding", action="store_true")
    parser.add_argument("--space-confirm", action="store_true")
    parser.add_argument("--end-waiting", action="store_true")
    parser.add_argument("--focus-order", action="store_true")
    parser.add_argument("--continue-reading", action="store_true")
    parser.add_argument("--record-continuation", action="store_true", help="sample baseline drift without asserting parity")
    parser.add_argument("--discussion-editing", action="store_true")
    parser.add_argument("--discussion-stop", action="store_true")
    parser.add_argument("--discussion-files", action="store_true", help="accept during-proof.txt in the foreground file picker")
    parser.add_argument("--ordinary-exercise", action="store_true")
    parser.add_argument("--unlock-transition", action="store_true", help="record the existing unlock popup through reply completion")
    parser.add_argument("--record-unlock-transition", action="store_true", help="record the old unlock behaviour without asserting parity")
    parser.add_argument("--unlock-at-send", action="store_true", help="send a new discussion with an already enabled unlock command")
    parser.add_argument("--record-unlock-at-send", action="store_true", help="record the old unlock notice when sending")
    parser.add_argument("--record-discussion", action="store_true", help="record old field state without asserting parity")
    args = parser.parse_args()
    if args.record_unlock_transition:
        args.unlock_transition = True
    if args.record_unlock_at_send:
        args.unlock_at_send = True
    if args.unlock_transition or args.unlock_at_send:
        args.ordinary_exercise = True
    if args.discussion_stop or args.discussion_files or args.ordinary_exercise:
        args.discussion_editing = True
    bridge = args.bridge.resolve()
    if not os.access(bridge, os.X_OK):
        parser.error("the AppKit probe requires an executable native bridge")
    if args.measure_output and not args.baseline_sources:
        parser.error("--measure-output requires --baseline-sources")
    with tempfile.TemporaryDirectory(prefix="texeed-native-practice-") as temporary:
        sandbox = Path(temporary).resolve()
        current = args.probe or build_probe(args.keep_probe or sandbox / "current", args.sources.resolve())
        retry_flags = ["--" + name.replace("_", "-") for name in ("end_waiting", "space_confirm", "record_retry", "legacy_retry", "user_stop", "narrow",
                       "wrapped", "layout_evidence", "connection_binding", "focus_order", "continue_reading", "record_continuation",
                       "discussion_editing", "discussion_stop", "discussion_files", "ordinary_exercise", "record_discussion",
                       "unlock_transition", "record_unlock_transition", "unlock_at_send", "record_unlock_at_send")
                       if getattr(args, name)]
        check(bridge, sandbox / "fixture", current.resolve(), retry_flags=retry_flags)
        if args.measure_output:
            baseline = build_probe(sandbox / "baseline", args.baseline_sources.resolve())
            variants = [("baseline", baseline), ("current", current)]
            pairs = []
            for index in range(9):
                pair = {}
                for name, binary in variants[::(-1 if index % 2 else 1)]:
                    flags = ("--focus-order",) if args.focus_order else ()
                    if args.continue_reading:
                        flags += ("--continue-reading",)
                        if name == "baseline":
                            flags += ("--record-continuation",)
                    if args.discussion_editing:
                        flags = ("--discussion-editing",)
                        if args.ordinary_exercise:
                            flags += ("--ordinary-exercise",)
                        if name == "baseline":
                            flags += ("--record-discussion",)
                    pair[name] = check(bridge, sandbox / f"measurement-{index}-{name}", binary.resolve(),
                                       measure=not (args.continue_reading or args.discussion_editing), retry_flags=flags)
                if index >= 2:
                    pairs.append(pair)
            args.measure_output.parent.mkdir(parents=True, exist_ok=True)
            args.measure_output.write_text(json.dumps(pairs, indent=2) + "\n")


if __name__ == "__main__":
    main()
