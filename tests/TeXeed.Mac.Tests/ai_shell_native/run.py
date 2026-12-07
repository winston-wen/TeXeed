#!/usr/bin/env python3
"""Exercise project-bound command approval with a pinned real PowerShell and a local model."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
from statistics import median
import runpy
import subprocess
import tempfile
from threading import Thread

HERE = Path(__file__).resolve().parent
SUPPORT = runpy.run_path(str(HERE.parent / "ai_related_revision_native/run.py"))
ROOT = SUPPORT["ROOT"]
ONCE = "Write-Output 'SYNTHETIC-SHELL-ONCE-731'"
SOURCE_TEXT = "\\documentclass{article}\n\\begin{document}Test\\end{document}\n"


def case(executable, bridge, pwsh, target, phase):
    with tempfile.TemporaryDirectory(prefix="texeed-ai-shell-") as folder:
        project = Path(folder).resolve()
        (project / "subfolder").mkdir()
        source = project / "main.tex"
        source.write_text(SOURCE_TEXT)
        for words in ([ "init", "-q", "--template=" ], ["add", "main.tex"], ["commit", "-qm", "SYNTHETIC-HISTORY"]):
            subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "user.name=Fixture",
                            "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", *words],
                           cwd=project, check=True, capture_output=True)
        home = target / "core"
        store = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
        store.parent.mkdir(parents=True)
        store.write_text(json.dumps(dict(ActiveConversationId="root", Conversations=[
            dict(Id="root", Title="Shell 夹具", Permission=1, Draft="其他草稿", Turns=[]),
            dict(Id="readonly", Title="只读夹具", Permission=2, Draft="独立草稿", Turns=[])])), encoding="utf-8")
        user = target / "user"
        user.mkdir()
        env = dict(os.environ, TEXEED_HOME=str(home), CFFIXED_USER_HOME=str(user), TEXEED_MAC_BRIDGE=str(bridge),
                   TEXEED_PWSH=str(pwsh), TEXEED_SHELL_FIXTURE_SECRET="SYNTHETIC-CREDENTIAL-827")
        calls, errors, results = [], [], []
        steps = [(ONCE, "", "SYNTHETIC-SHELL-ONCE-731"), (ONCE, "", "SYNTHETIC-SHELL-ONCE-731"),
                 (ONCE, "", "SYNTHETIC-SHELL-ONCE-731"),
                 ("Write-Output 'NOT-EXECUTED-FEEDBACK'", "", "先给只读结果\n不要修改数据库"),
                 (ONCE, "subfolder", "拒绝"), ("git log --oneline -1", "", "SYNTHETIC-HISTORY"),
                 ("git log --oneline -2", "", "SYNTHETIC-HISTORY"), ("git status --short", "", "拒绝")]
        if phase == "readonly":
            steps = [("Write-Output 'READONLY-NOT-EXECUTED'", "", "权限")]
        elif phase == "baseline":
            steps = [(ONCE, "", "权限")]
        elif phase == "sample":
            steps = steps[:1]
        else:
            steps.append(("[IO.File]::AppendAllText('main.tex', '% SYNTHETIC-SHELL-LOCAL-EDIT' + [char]10); Write-Output 'EDITED-FIXTURE'", "", "EDITED-FIXTURE"))
        index = 0
        class Model(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass
            def do_POST(self):
                try:
                    nonlocal index
                    payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                    calls.append(payload)
                    assert index < len(steps), (index, calls)
                    name, directory, expected = steps[index]
                    identity = f"shell-{index+1}"
                    tools = {tool["name"] for group in payload["tools"] for tool in group.get("tools", [group])
                             if tool.get("name")}
                    assert ("shell" in tools) == (phase not in ("readonly", "baseline")), tools
                    prior = next((entry for entry in payload["input"] if entry.get("type") == "function_call_output"
                                  and entry["call_id"] == identity), None)
                    if prior is None:
                        if index == 0 and phase != "readonly":
                            assert source.read_text() == SOURCE_TEXT, "An unsent dirty source was saved before user consent"
                        reply = dict(type="function_call", name="shell", call_id=identity, id=identity,
                            arguments=json.dumps(dict(command=name, working_directory=directory, timeout_seconds=15,
                                intent="核对合成项目", impact="只读取合成数据或输出一行文本。"),ensure_ascii=False))
                    else:
                        value = prior["output"]
                        assert expected in value, (index, expected, value)
                        if index in (0, 1, 2, 5, 6, 8) and phase not in ("readonly", "baseline"):
                            assert "退出码：0" in value and source.read_text().startswith("% 已保存的未提交源码"), value
                        else:
                            assert "退出码：" not in value, value
                        if index == 3:
                            assert "这不是批准原命令" in value, value
                        results.append(value)
                        index += 1
                        reply = SUPPORT["outcome"]("任务完成：" + expected)
                    response = dict(type="response.completed",response=dict(id=f"loopback-shell-{len(calls)}", status="completed",output=[reply]))
                    data = ("data: " + json.dumps(response,ensure_ascii=False) + "\n\n").encode()
                    self.send_response(200)
                    self.send_header("Content-Type","text/event-stream")
                    self.send_header("Content-Length",str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except (AssertionError, ValueError, TypeError, KeyError) as error:
                    errors.append(repr(error))
                    self.send_error(422,"Fixture mismatch")

        with ThreadingHTTPServer(("127.0.0.1",0),Model) as server:
            thread = Thread(target=server.serve_forever,daemon=True)
            thread.start()
            try:
                config = dict(command="aiConfigure", root=str(project), aiProfile=dict(id="loopback", name="Mock",
                    baseUrl=f"http://127.0.0.1:{server.server_port}/v1",model="fixture",kind="responses",reasoningEffort=""),activateProfile=True)
                response = subprocess.run([bridge],input=json.dumps(config),env=env,text=True,capture_output=True,timeout=20,check=True)
                assert json.loads(response.stdout)["ok"],response
                result = subprocess.run([executable,project,phase],env=env,text=True,capture_output=True,timeout=120)
                (target/"probe.log").write_text(result.stdout+result.stderr)
                assert result.returncode==0 and not errors,(phase,result.stderr,errors)
                assert index==len(steps) and len(calls)==2*len(steps), (index,len(calls))
            finally:
                server.shutdown()
                thread.join()
        if phase in ("readonly", "baseline"):
            assert source.read_text()==SOURCE_TEXT
        else:
            suffix = "% SYNTHETIC-SHELL-LOCAL-EDIT\n" if phase == "approved" else ""
            assert source.read_text()=="% 已保存的未提交源码\n"+SOURCE_TEXT+suffix
            notebook=json.loads(store.read_text())
            other=next(c for c in notebook["Conversations"] if c["Id"]=="readonly")
            assert other["Draft"]=="独立草稿" and not other["Turns"]
        return {"layoutAndRuns":json.loads(result.stdout),"results":results}


def compare_layout(layout):
    reference = json.loads((ROOT / "tests/performance-baselines/macos-ai-shell-20261207/kuma.json").read_text())
    mapping = {"outerScroll":"Scroll", "mainStack":"Stack", "explanation":"Question",
               "expander":"Detail", "toggle":"查看命令全文", "editor":"PreviewPane",
               "buttonPanel":"Choices", "feedback":"Opinion", "input":"OpinionScroll", "submit":"提交"}
    measured = {}
    for state in reference["states"]:
        stage = state["stage"]
        native = layout[stage]
        mac = {v["role"].removeprefix("TeXeed.AI.ShellApproval."):v["frame"] for v in native["roles"]}
        def same(label, a, b, tolerance=1e-6):
            gap = max(abs(x-y) for x,y in zip(a,b,strict=True))
            assert gap <= tolerance, (stage, label, a, b)
            measured[stage+"/"+label] = gap
        same("client", native["client"], state["client"][2:], 0.5)
        for role,label in mapping.items():
            box = state["roles"][role]["box"]
            if box is None:
                continue
            if role == "input":
                box = [box[0]+1,box[1]+1,box[2]-2,box[3]-2] # inset inside the AppKit outline
            same(role,mac[label],box)
        for button in state["roles"]["buttons"]:
            same(button["caption"],mac[button["caption"]],button["box"])
    return max(measured.values())


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app",type=Path,required=True)
    parser.add_argument("--pwsh",type=Path,required=True)
    parser.add_argument("--output",type=Path,required=True)
    parser.add_argument("--probe",type=Path)
    parser.add_argument("--baseline-source",type=Path)
    parser.add_argument("--baseline-bridge",type=Path)
    parser.add_argument("--pairs",type=int,default=0)
    args=parser.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    trial=Path(tempfile.mkdtemp(prefix="shell-",dir=args.output.resolve()))
    print(trial,flush=True)
    resources=args.app.resolve()/"Contents/Resources"
    bridge=resources/"Runtime/TeXeed.Mac.Bridge"
    probe=args.probe.resolve() if args.probe else SUPPORT["build"](ROOT,trial/"candidate",resources,("-D","TEXEED_SHELL_NATIVE"),HERE/"Probe.swift")
    report={phase:case(probe,bridge,args.pwsh.resolve(),trial/phase,phase) for phase in ("approved","readonly")}
    report["layoutMaxDelta"] = compare_layout(report["approved"]["layoutAndRuns"])
    if args.pairs:
        old = SUPPORT["build"](args.baseline_source.resolve(),trial/"baseline",resources,(),HERE/"Probe.swift")
        pairs=[]
        for i in range(args.pairs):
            phases = (("before",old,args.baseline_bridge.resolve(),"baseline"),("after",probe,bridge,"sample"))
            if i % 2: phases=phases[::-1]
            pairs.append({label:case(exe,core,args.pwsh.resolve(),trial/f"{i+1}-{label}",phase)["layoutAndRuns"]["step-1"]
                          for label,exe,core,phase in phases})
        report["pairs"]=pairs
        report["pairedMedian"]={key:median(sample["after"][key]-sample["before"][key] for sample in pairs)
                                 for key in ("milliseconds","netHeap","visibleControls")}
    (trial/"summary.json").write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")
    print(json.dumps(report,ensure_ascii=False))


if __name__=="__main__":
    main()
