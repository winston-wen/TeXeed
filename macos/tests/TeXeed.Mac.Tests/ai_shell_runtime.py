#!/usr/bin/env python3
"""Check the optional TeXeed shell host with a real local PowerShell and an isolated project."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("pwsh", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="texeed-shell-core-") as tmp:
        base = Path(tmp).resolve()
        root = base / "project"
        root.mkdir()
        core = base / "core"
        store = core / "ai/projects" / (sha256(str(root).upper().encode()).hexdigest().upper() + ".json")
        store.parent.mkdir(parents=True)
        notebook = dict(ActiveConversationId="c", Conversations=[dict(Id="c", Permission=1, Turns=[])])
        store.write_text(json.dumps(notebook))
        env = dict(os.environ, TEXEED_HOME=str(core), TEXEED_PWSH=str(args.pwsh.resolve()),
                   TEXEED_SHELL_FIXTURE_SECRET="SYNTHETIC-PRIVATE-VALUE")
        def request(command, timeout=20, key=None):
            return json.dumps(dict(command="aiProjectRunShell", root=str(root), projectShell=dict(
                notebookRoot=str(root), conversationId="c", command=command, workingDirectory=str(root),
                intent="本机可逆功能回归", impact="只操作隔离夹具",
                timeoutSeconds=timeout, grantKey=key if key is not None else f"{root}\nexact:{command.strip()}")))
        def call(command, timeout=20, key=None):
            raw = subprocess.run([args.bridge.resolve()], input=request(command, timeout, key), env=env,
                                 text=True, capture_output=True, check=True, timeout=timeout+15)
            return json.loads(raw.stdout)
        result = call("if($env:TEXEED_SHELL_FIXTURE_SECRET) { throw 'environment not isolated' }; Write-Output '合成标准输出'; [Console]::Error.WriteLine('合成标准错误'); exit 7")
        assert result["ok"] and all(word in result["result"] for word in ("退出码：7", "合成标准输出", "合成标准错误")), result
        result = call("[Console]::Write(('x' * 50000))")
        assert result["ok"] and "输出截断" in result["result"] and len(result["result"]) < 25000, result
        result = call("Start-Sleep -Seconds 4; [IO.File]::WriteAllText('unexpected-timeout.txt','marker')",timeout=1)
        assert result["ok"] and "超时" in result["result"] and not (root/"unexpected-timeout.txt").exists(), result
        process = subprocess.Popen([args.bridge.resolve()], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True)
        process.stdin.write(request("Start-Sleep -Seconds 4; [IO.File]::WriteAllText('unexpected-cancel.txt','marker')"))
        process.stdin.close()
        process.stdin = None
        time.sleep(0.9)
        process.terminate()
        stdout,_ = process.communicate(timeout=8)
        result = json.loads(stdout)
        assert not result["ok"] and "取消" in result["error"] and not (root/"unexpected-cancel.txt").exists(),result
        assert not call("Write-Output 'x'", key="unapproved")["ok"]
        notebook["Conversations"][0]["Permission"] = 2
        store.write_text(json.dumps(notebook))
        result = call("Write-Output 'x'")
        assert not result["ok"] and "只读" in result["error"], result
        print("PASS: real PowerShell Unicode, separated streams and exit code, bounded output, timeout/stop, stale grant and permission, private environment")


if __name__ == "__main__":
    main()
