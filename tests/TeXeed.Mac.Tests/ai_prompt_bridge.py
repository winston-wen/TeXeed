"""Capture the actual conversation instructions sent to a local Responses service."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

from ai_project_bridge import Plan, bridge_command, encode, server_for


MARKERS = (
    "不要添加一个包裹全文的统一一级标题",
    "有意义的分节标题开始",
    "Markdown 一级标题 #",
    "不自行添加数字",
    "克制使用加粗",
    "纯数字优先直接写作普通文本",
    r"\eqref{1:eq:receiver-w}",
    "宿主会真实编译检查排版",
    "{{textarea:字段id}}",
    "{{file:字段id:用途}}",
)


class PromptPlan(Plan):
    def response(self, payload):
        self.payloads.append(payload)
        return self.finish()


def run(bridge, kind):
    with tempfile.TemporaryDirectory(prefix="texeed-prompt-") as folder:
        sandbox = Path(folder).resolve()
        project = sandbox / "project"
        project.mkdir()
        env = dict(os.environ, TEXEED_HOME=str(sandbox / "state"))
        plan = PromptPlan(kind)
        with server_for(plan) as port:
            def call(command, **fields):
                result = subprocess.run(bridge,
                    input=encode(dict(command=command, root=str(project), **fields)),
                    capture_output=True, env=env, timeout=15)
                assert result.returncode == 0, result.stderr
                response = json.loads(result.stdout)
                assert response["ok"], response
                return response["result"]

            address = f"http://127.0.0.1:{port}/v1"
            # The optional ChatGPT test requires a disposable bridge whose fixed resource is rerouted to this loopback address.
            if kind == "chatgpt":
                env["TEXEED_TEST_CHATGPT_RESOURCE"] = address
            profile = dict(id=kind, name="Local prompt", kind=kind, baseUrl=address,
                           model="fixture", reasoningEffort="")
            call("aiConfigure", aiProfile=profile)
            conversation = call("aiNotebook")["activeConversationId"]
            text = "解释计算过程，给出一段推导。"
            output = call("aiSend", text=text, conversationId=conversation, profileId=kind, bearer="test-token")
            assert output["conversations"][0]["turns"][-1]["answer"] == "项目工具核验完成。"
            assert len(plan.payloads) == 1, len(plan.payloads)
            message = plan.payloads[0]
            instructions = message["instructions"]
            assert all(marker in instructions for marker in MARKERS), (
                kind, [marker for marker in MARKERS if marker not in instructions])
            assert "PowerShell" not in instructions and "compile_project" not in instructions
            assert not any(tool.get("name") == "project" for tool in message["tools"])
            assert instructions.count("Markdown 一级标题 #") == 1
            assert all(text not in line for line in instructions.splitlines())
            print(f"{kind}: sent shared presentation instructions; no project tool capability")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--profile", choices=("responses", "magpie", "chatgpt"), action="append")
    options = parser.parse_args()
    for profile in options.profile or ("responses", "magpie"):
        run(bridge_command(options.bridge), profile)
