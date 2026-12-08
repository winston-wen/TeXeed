#!/usr/bin/env python3
"""Exercise a primary AI revision and related turn review via AppKit and a local Responses server."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile
from threading import Thread
from time import monotonic, sleep

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
INSTRUCTION = "请改写第 1 轮：把约定改为 x=2，并同步确实沿用了这个定义的结论。"
BEFORE = "因此约定 $x=1$。"
BOUND_NOTE = "把这个式子改为 x=2。"
DISCUSSION_NOTE = "只解释这句话，不要修改。"
DISCUSSION_REPLY = "这句正文限定了约定的适用范围。"
RECEIPT_DRAFT = "等待改稿时接着写的草稿。"
AFTER = "因此约定 $x=2$。"
FORMULA = r"$$x=1\label{a}\tag{1}$$"
RELATED = r"沿用公式 \eqref{1:a}。" + BEFORE
OTHER = "独立结论保持原样。"
USER_EDIT = " 用户先前整理。"
USER_PRIMARY_OPINION = "主审批意见\n换行保留"
USER_RELATED_OPINION = "连带审批意见\n换行保留"
ADJUSTED_PRIMARY = " 根据主审批意见处理。"
ADJUSTED_RELATED = " 根据连带审批意见处理。"
AT = "2026-12-06T00:00:00Z"


def build(root, output, resources, flags=(), probe_source=HERE / "Probe.swift"):
    bundle = output / "TeXeedRevisionProbe.app"
    executable = bundle / "Contents/MacOS/TeXeedRevisionProbe"
    executable.parent.mkdir(parents=True)
    (bundle / "Contents/Info.plist").write_text("""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.texeed.local.related-revision-probe</string>
<key>CFBundleExecutable</key><string>TeXeedRevisionProbe</string>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>""")
    target = bundle / "Contents/Resources"
    target.mkdir()
    if resources:
        for child in resources.iterdir():
            if child.name != "Runtime":
                (target / child.name).symlink_to(child)
    sources = sorted(path for path in (root / SOURCE).glob("*.swift") if path.name != "AppDelegate.swift")
    probe = output / "Probe.swift"
    shutil.copyfile(probe_source, probe)
    subprocess.run(["swiftc", "-O", "-j", "6", "-swift-version", "5", "-parse-as-library", *flags, *sources, probe,
                    "-o", executable], check=True, timeout=180)
    return executable


def edit(row, new_text):
    parts = [{"kind": "text", "value": new_text}]
    parts.extend({"kind": "keep", "value": part["value"]} for part in row["parts"] if part["kind"] == "keep")
    return {"position": "replace", "row": row["id"], "paragraphs": [{"level": row["level"], "parts": parts}]}


def outcome(text):
    return {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]}


def function(name, suffix, **arguments):
    identity = "relation-fixture-" + suffix
    return {"type": "function_call", "name": name, "call_id": identity, "id": identity,
            "arguments": json.dumps(arguments, ensure_ascii=False)}


def run_trial(executable, bridge, directory, phase, before=False, formal=False, record_viewport=False, legacy_receipt=False):
    project = directory / "project"
    project.mkdir(parents=True)
    (project / "main.tex").write_text("\\documentclass{article}\n\\begin{document}Probe\\end{document}\n")
    home = directory / "core"
    user_home = directory / "user"
    user_home.mkdir()
    path = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    path.parent.mkdir(parents=True)
    def turn(identity, question, answer):
        return dict(Id=identity, Question=question, Answer=answer, CreatedAt=AT, SentAt=AT, AnsweredAt=AT,
                    Segments=[dict(Id=identity + "-answer", Kind="final", Text=answer, CreatedAt=AT)])
    primary = turn("a1", "公式定义？", BEFORE + "\n\n" + FORMULA)
    related = turn("a2", "这一约定用于后面吗？", RELATED)
    related["EquationReferenceTurns"] = {"1:a": "a1"}
    later = OTHER
    if phase == "viewport":
        later += "".join(f"\n\n无关答复的第 {i} 段。" for i in range(1, 33))
    unrelated = turn("a3", "无关问题？", later)
    original = dict(Id="root", Title="改稿关联", Permission=1 if phase in ("ask", "deny", "close", "permission", "version", "feedback", "direction") else 0,
                    Turns=[primary, related, unrelated], Draft="保留未提交的其他材料")
    path.write_text(json.dumps(dict(ActiveConversationId="root", Conversations=[original]), ensure_ascii=False))
    environment = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(user_home), TEXEED_MAC_BRIDGE=str(bridge))
    if record_viewport:
        environment["TEXEED_RECORD_REVISION_VIEWPORT"] = "1"

    def hold_reply(name):
        (project / f"{name}.entered").touch()
        release = project / f"{name}.release"
        deadline = monotonic() + 12
        while not release.exists() and monotonic() < deadline:
            sleep(.02)
        assert release.exists(), name

    def extend(change, name, count):
        change["paragraphs"].extend({"level": 0, "parts": [{"kind": "text", "value": f"{name}新增第 {i} 段。"}]}
                                    for i in range(1, count + 1))

    def call(command, **fields):
        config = dict(command=command, root=str(project), **fields)
        config.setdefault("conversationId", "root")
        p = subprocess.run([bridge], input=json.dumps(config, ensure_ascii=False), text=True, capture_output=True,
                           env=environment, check=True, timeout=25)
        result = json.loads(p.stdout)
        assert result["ok"], (command, result)
        return result["result"]

    notebook = call("aiNotebook")
    segment = notebook["conversations"][0]["turns"][0]["segments"][0]
    start = segment["text"].index(FORMULA)
    branch = call("aiBranch", preserveActiveConversation=True, answerSelection=dict(turnId="a1", segmentId=segment["id"],
                  revision=segment["revision"], offset=start, length=len(FORMULA), quote=FORMULA))
    child = branch["branchConversationId"]
    call("aiDraft", conversationId=child, text="保留子会话草稿", preserveActiveConversation=True)
    if phase == "annotation":
        for quote, text in [(FORMULA, BOUND_NOTE), (BEFORE, DISCUSSION_NOTE)]:
            call("aiAnnotationAdd", text=text, annotation=dict(kind="answer", answer=dict(
                turnId="a1", segmentId=segment["id"], revision=segment["revision"],
                offset=segment["text"].index(quote), length=len(quote), quote=quote)))
        call("aiFocusConversation", conversationId=child)
        target = call("aiRevisionTarget", text="")
        assert target["turnId"] == "a1" and len(target["annotationIds"]) == 1, target
        assert target["annotationInstructions"] == [BOUND_NOTE], target
        assert json.loads(path.read_text())["ActiveConversationId"] == child
    if phase == "draft":
        draft = call("aiRevision", turnId="a2")
        row = draft["rows"][0]
        parts = [{"kind": part["kind"], "value": part["value"]} for part in row["parts"]]
        parts.append({"kind": "text", "value": USER_EDIT})
        call("aiRevisionDraft", turnId="a2", revisionVersion=draft["version"], revisionChanges=[
            {"position": "replace", "row": row["id"], "paragraphs": [{"level": row["level"], "parts": parts}]}])
    records = []
    related_calls = []
    model_errors = []
    proposed = None
    primary_proposals = 0

    class LocalModel(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            nonlocal proposed, primary_proposals
            try:
                payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                records.append(payload)
                inputs = payload["input"]
                setup = json.loads(inputs[0]["content"])
                results = {item["call_id"].rsplit("-", 1)[-1]: item["output"] for item in inputs if item.get("type") == "function_call_output"}
                if "target" in setup:
                    assert setup["target"] == "a1", setup
                    if phase == "annotation":
                        annotation, = setup["annotations"]
                        assert setup["instruction"] == "" and annotation["instruction"] == BOUND_NOTE, setup
                        assert "x=1" in annotation["snapshotQuote"] and "x=1" in annotation["formulaSource"], annotation
                        assert annotation["segment"] == "a1-answer" and annotation["originalNumber"] == annotation["currentNumber"], annotation
                        book = json.loads(path.read_text())
                        parent = book["Conversations"][0]
                        if legacy_receipt:
                            assert len(parent["Turns"]) == 3 and len(parent["Entries"]) == 2, parent
                        else:
                            discussion, = setup["discussionReferences"]
                            assert discussion["instruction"] == DISCUSSION_NOTE and discussion["snapshotQuote"] == BEFORE, discussion
                            receipt = parent["Turns"][-1]
                            assert receipt["Incomplete"] and receipt["Prompt"] == "" and not parent["Entries"], parent
                            assert [item["Question"] for item in receipt["SentAnnotations"]] == [BOUND_NOTE, DISCUSSION_NOTE]
                        hold_reply("receipt")
                    else:
                        assert INSTRUCTION in setup["instruction"], setup
                    if phase == "direction" and "directionprimary" not in results and not setup.get("decisionNotes"):
                        assert any(tool["name"] == "project" and [t["name"] for t in tool["tools"]] == ["ask_user"] for tool in payload["tools"])
                        reply = function("ask_user", "directionprimary", question="应当怎样改变约定？",
                            options=[dict(label="改成二", description="令 x=2。"), dict(label="保留一", description="维持 x=1。")])
                    else:
                        primary_proposals += 1
                        if phase == "direction":
                            if primary_proposals == 1:
                                assert results["directionprimary"] == "用户选择：改成二", results
                            else:
                                assert setup["decisionNotes"] == [dict(question="应当怎样改变约定？", result="用户选择：改成二")], setup
                        extra = ""
                        if phase in ("feedback", "direction") and primary_proposals > 1:
                            feedback, = setup["approvalFeedback"]
                            assert feedback["text"] == USER_PRIMARY_OPINION and AFTER in feedback["preview"], setup
                            assert primary_proposals == 2
                            extra = ADJUSTED_PRIMARY
                        changes = [edit(row, row["text"].replace("x=1", "x=2") + (extra if row["text"] == BEFORE else ""))
                                   for row in setup["rows"] if "x=1" in row["text"] and (phase != "annotation" or row["text"] == FORMULA)]
                        assert len(changes) == (1 if phase == "annotation" else 2), setup
                        if phase == "viewport":
                            extend(changes[0], "原轮", 22)
                            hold_reply("primary")
                        proposal = dict(target="a1", version=setup["version"], changes=changes, clarification=None)
                        if phase == "annotation" and not legacy_receipt:
                            proposal["discussion"] = DISCUSSION_REPLY
                        reply = outcome(json.dumps(proposal, ensure_ascii=False))
                else:
                    assert setup["potentiallyAffected"][0]["target"] == "a2" and len(setup["potentiallyAffected"]) == 1, setup
                    changed_text = FORMULA.replace("x=1", "x=2") if phase == "annotation" else AFTER
                    assert changed_text in setup["savedAnswer"] and BEFORE in setup["before"] and setup["downstreamSnapshots"], setup
                    if phase == "annotation":
                        assert BOUND_NOTE in setup["instruction"] and DISCUSSION_NOTE not in setup["instruction"], setup
                    related_calls.append(payload)
                    if phase == "direction" and "directionrelated" not in results:
                        reply = function("ask_user", "directionrelated", question="怎么处理相关结论？",
                            options=[dict(label="只记录", description="不改正文。"), dict(label="同步相关结论", description="改写实际依赖处。")])
                    elif not formal and "guard" not in results:
                        if phase == "direction":
                            assert results["directionrelated"] == "用户选择：同步相关结论", results
                        reply = function("read_related_answer_revision", "guard", target="a3", start_row=0, max_rows=2)
                    elif not formal and "premature" not in results:
                        assert "相关轮次" in results["guard"], results
                        reply = function("apply_answer_revision", "premature", target="a2", version="unread-version", changes=[])
                    elif "read" not in results:
                        assert formal or "先读取" in results["premature"], results
                        reply = function("read_related_answer_revision", "read", target="a2", start_row=0, max_rows=2)
                    elif phase == "skip":
                        assert json.loads(results["read"])["target"] == "a2"
                        reply = outcome("已经复核，本轮无需进一步写回。")
                    elif "write" not in results:
                        page = json.loads(results["read"])
                        assert page["target"] == "a2" and page["turn"] == 2 and BEFORE in page["rows"][0]["text"], page
                        proposed = dict(target="a2", version=page["version"],
                                        changes=[edit(page["rows"][0], page["rows"][0]["text"].replace(BEFORE, AFTER))])
                        if phase == "viewport":
                            extend(proposed["changes"][0], "连带轮", 16)
                            hold_reply("related")
                        assert phase != "draft" or USER_EDIT in page["rows"][0]["text"], page
                        if phase in ("feedback", "direction") and "opinion" not in results:
                            reply = function("apply_answer_revision", "opinion", **proposed)
                        else:
                            if phase in ("feedback", "direction"):
                                assert "尚未保存" in results["opinion"] and USER_RELATED_OPINION in results["opinion"], results
                                proposed["changes"][0]["paragraphs"][0]["parts"][0]["value"] += ADJUSTED_RELATED
                            reply = function("apply_answer_revision", "write", **proposed)
                    else:
                        expected = {"deny": "拒绝", "close": "拒绝", "permission": "只读", "version": "最新稿"}.get(phase, "已保存到第 2 轮")
                        assert expected in results["write"], results
                        if not formal and "repeat" not in results:
                            reply = function("apply_answer_revision", "repeat", **proposed)
                        else:
                            assert formal or expected in results["repeat"], results
                            reply = outcome("复核已结束。")
                response = {"type": "response.completed", "response": {"id": f"loopback-{len(records)}", "status": "completed", "output": [reply]}}
                data = ("data: " + json.dumps(response, ensure_ascii=False) + "\n\n").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            except (AssertionError, ValueError, KeyError, IndexError, TypeError) as error:
                model_errors.append(str(error))
                self.send_error(422, "Fixture mismatch")

    with ThreadingHTTPServer(("127.0.0.1", 0), LocalModel) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            call("aiConfigure", aiProfile=dict(id="loopback", name="Mock", baseUrl=f"http://127.0.0.1:{server.server_port}/v1",
                 model="fixture", reasoningEffort="", kind="responses"), activateProfile=True)
            args = [executable, project, phase, child]
            if before:
                args.append("--before")
            if legacy_receipt:
                args.append("--legacy-receipt")
            def run(arguments, log):
                res = subprocess.run(arguments, env=environment, text=True, capture_output=True, timeout=45)
                (directory / log).write_text(res.stdout + res.stderr)
                assert res.returncode == 0 and not model_errors, (phase, res.stdout, res.stderr, model_errors)
                return json.loads(res.stdout)
            result = run(args, "probe.log")
            if not formal and phase in ("full", "ask", "draft", "feedback", "direction", "annotation"):
                result.update(run([*args, "--reopen"], "reopen.log"))
            if before:
                assert not related_calls
            else:
                assert related_calls
            stored = json.loads(path.read_text())
            parent, branch_state = stored["Conversations"]
            turns = parent["Turns"]
            source_history = turns[0]["RevisionHistory"]
            assert len(source_history) == 2 and source_history[1]["Author"] == "ai"
            assert (FORMULA.replace("x=1", "x=2") if phase == "annotation" else AFTER) in turns[0]["Answer"]
            related_history = turns[1].get("RevisionHistory") or []
            wrote_related = not before and phase in ("full", "ask", "draft", "feedback", "direction", "viewport", "annotation")
            assert len(related_history) == (3 if phase == "draft" else 2 if wrote_related or phase == "version" else 0), turns[1]
            latest = RELATED.replace(BEFORE, AFTER) if wrote_related else RELATED
            if phase in ("feedback", "direction"):
                assert primary_proposals == 2 and ADJUSTED_PRIMARY in turns[0]["Answer"]
                latest += ADJUSTED_RELATED
            if phase == "version":
                latest += " 另一个窗口的手稿。"
                assert related_history[1]["Author"] == "user"
            if phase == "draft":
                latest += USER_EDIT
                assert related_history[1]["Author"] == "user" and related_history[2]["Author"] == "ai"
                assert related_history[1]["Sources"]["a2-answer"] == RELATED + USER_EDIT
                assert turns[1].get("UserRevisionDraft") is None
            if phase == "viewport":
                latest += "".join(f"\n\n连带轮新增第 {i} 段。" for i in range(1, 17))
            assert turns[1]["Answer"] == latest and turns[2]["Answer"] == later and not turns[2].get("RevisionHistory")
            assert not branch_state.get("Turns") and branch_state["BranchAnchor"]["PreviewSource"] == "x=1"
            assert branch_state["InheritedTurns"][0]["Answer"] == primary["Answer"]
            if phase == "annotation":
                assert stored["ActiveConversationId"] == child
                assert parent["Draft"] == RECEIPT_DRAFT
                assert BEFORE in turns[0]["Answer"]
                if legacy_receipt:
                    assert len(parent["Entries"]) == 2 and len(turns) == 3
                else:
                    assert not parent["Entries"] and len(turns) == 4
                    receipt = turns[-1]
                    assert not receipt["Incomplete"] and not receipt.get("RevisionHistory"), receipt
                    assert [item["Question"] for item in receipt["SentAnnotations"]] == [BOUND_NOTE, DISCUSSION_NOTE]
                    assert "x=1" in receipt["SentAnnotations"][0]["AnswerAnchor"]["Quote"]
                    assert r"\eqref{1:a}" in receipt["Answer"] and DISCUSSION_REPLY in receipt["Answer"], receipt
                    if not formal:
                        rendered = call("aiNotebook", preserveActiveConversation=True)["conversations"][0]["turns"][-1]
                        assert [item.get("citationHistory") is not None for item in rendered["references"]] == [True, False]
                        result["updatedCitationMarkers"] = [True, False]
            if wrote_related:
                assert related_history[0]["Sources"]["a2-answer"] == RELATED and related_history[-1]["Author"] == "ai"
                if not formal:
                    count = len(records)
                    replay = call("aiRevisionReviewRelated", turnId="a1", text=INSTRUCTION,
                                  revisionOperationId=source_history[-1]["OperationId"], profileId="loopback")
                    assert not replay["turns"] and len(records) == count, replay
                    result["persistedReplayNoNewWrite"] = True
            result.update(phase=phase, noUnrelatedWrites=True, originalChildSnapshot=True, relatedRequests=len(related_calls))
            (directory / "requests.json").write_text(json.dumps(records, ensure_ascii=False, indent=2) + "\n")
            return result
        finally:
            server.shutdown()
            thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--resources", type=Path)
    parser.add_argument("--source-root", type=Path, default=ROOT)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline-binary", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--paired-phase", choices=("full", "ask", "viewport", "annotation"),
                        help="Compare the same phase in both versions, with related review enabled on both")
    parser.add_argument("--before", action="store_true")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--activation", action="store_true", help="measure native window activation in foreground")
    phases = ("full", "ask", "deny", "close", "permission", "version", "skip", "draft", "feedback", "direction")
    parser.add_argument("--phase", choices=(*phases, "viewport", "annotation"), action="append")
    parser.add_argument("--record-viewport", action="store_true", help="record baseline motion without asserting a stable view")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-ai-related-revision")
    args = parser.parse_args()
    if not args.activation and not args.build_only and args.bridge is None:
        parser.error("--bridge is required for the related revision workflow")
    if not args.activation and bool(args.baseline_binary) != bool(args.baseline_bridge):
        parser.error("Supply the baseline binary and bridge together")
    args.output.mkdir(exist_ok=True, parents=True)
    directory = Path(tempfile.mkdtemp(prefix="native-", dir=args.output.resolve()))
    print(directory, flush=True)
    probe_source = HERE / ("ActivationProbe.swift" if args.activation else "Probe.swift")
    binary = args.binary.resolve() if args.binary else build(args.source_root, directory, args.resources, probe_source=probe_source)
    print(binary, flush=True)
    if args.build_only:
        return
    if args.activation:
        def sample(executable, log):
            # WindowServer and the previous app finish processing deactivation after the probe exits.
            sleep(0.45)
            result = subprocess.run([executable], text=True, capture_output=True, timeout=40)
            (directory / log).write_text(result.stdout + result.stderr)
            assert result.returncode == 0, result.stderr
            return json.loads(result.stdout)

        def check_focus(trace):
            states = {(row["phase"], row["stage"]): row for row in trace["trace"]}
            assert trace["projectEditorStayedFocused"] and trace["projectEdited"] and trace["caretPreserved"], trace
            active = states["cancel-on-owner", "cancelled"]
            assert (active["key"], active["projectFocus"], active["result"]) == ("project", "项目输入框", "deny"), active
            other = states["cancel-on-other-window", "cancelled"]
            assert (other["key"], other["otherFocus"], other["result"]) == ("other", "项目输入框", "deny"), other
            background = states["cancel-in-background", "cancelled"]
            assert trace["backgroundChecked"] and not background["activeApp"] and background["foreground"] == "prior", background
            assert states["approve", "approval-returned"]["dialogFocus"] == "其他意见", trace
            for phase, stage, result in (("approve", "approved", "approve"), ("deny", "finished", "deny"),
                                         ("close", "finished", "deny"), ("minimize", "finished", "deny")):
                closed = states[phase, stage]
                assert (closed["key"], closed["projectFocus"], closed["result"]) == ("project", "window", result), closed

        if args.baseline_binary:
            pairs = []
            for index in range(args.samples + 1):
                configs = [("baseline", args.baseline_binary.resolve()), ("candidate", binary)]
                if index % 2:
                    configs.reverse()
                pair = {label: sample(executable, f"{index}-{label}.log") for label, executable in configs}
                check_focus(pair["candidate"])
                if index:
                    pairs.append(pair)
                print(f"Activation pair {index}/{args.samples}", flush=True)
            metrics = ("elapsedMs", "netLiveBytes", "ownedVisibleViews", "cancelMs", "cancelNetLiveBytes")
            trace = {key: dict(baseline=median(p["baseline"][key] for p in pairs),
                               candidate=median(p["candidate"][key] for p in pairs),
                               pairedDelta=median(p["candidate"][key] - p["baseline"][key] for p in pairs)) for key in metrics}
            trace["pairs"] = pairs
        else:
            trace = sample(binary, "probe.log")
            if not args.before:
                check_focus(trace)
        (directory / "activation.json").write_text(json.dumps(trace, ensure_ascii=False, indent=2) + "\n")
        return
    bridge = args.bridge.resolve()
    if args.baseline_binary:
        pairs = []
        phase = args.paired_phase or "full"
        warmups = 2 if phase in ("viewport", "annotation") else 0
        for index in range(args.samples + warmups):
            configs = [("baseline", args.baseline_binary.resolve(), args.baseline_bridge.resolve(), not args.paired_phase),
                       ("candidate", binary, bridge, False)]
            if index % 2:
                configs.reverse()
            pair = {label: run_trial(exe, core, directory / f"{index+1}-{label}", phase, before, formal=True,
                                     record_viewport=phase == "viewport" and label == "baseline",
                                     legacy_receipt=phase == "annotation" and label == "baseline")
                    for label, exe, core, before in configs}
            if index >= warmups:
                pairs.append(pair)
                print(f"Paired {len(pairs)}/{args.samples}", flush=True)
        keys = ("elapsedMilliseconds", "visiblePrimaryMilliseconds", "netLiveHeapAt520ms", "visibleControls")
        if phase == "ask":
            keys += ("approvalReadyMilliseconds", "approvalVisibleControls")
        if phase == "annotation":
            keys += ("waitingMilliseconds", "waitingNetHeap", "waitingVisibleControls")
        readings = {key: dict(baseline=median(p["baseline"][key] for p in pairs),
                              candidate=median(p["candidate"][key] for p in pairs),
                              pairedDelta=median(p["candidate"][key] - p["baseline"][key] for p in pairs)) for key in keys}
        result = dict(phase=phase, medians=readings, pairs=pairs)
    else:
        selected = args.phase or (["full"] if args.before else phases)
        result = {phase: run_trial(binary, bridge, directory / phase, phase, args.before,
                                   record_viewport=args.record_viewport) for phase in selected}
    (directory / "evidence.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(result.get("medians", result), ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
