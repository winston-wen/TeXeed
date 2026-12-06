#!/usr/bin/env python3
"""Run AppKit source-link fixtures with only temporary source and history."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("bridge", type=Path)
parser.add_argument("probe", type=Path)
parser.add_argument("--measure", action="store_true")
args = parser.parse_args()
with tempfile.TemporaryDirectory(prefix="texeed-chat-source-") as folder:
    isolation = Path(folder).resolve()
    project = isolation / "project"
    project.mkdir()
    source = project / "main.tex"
    source.write_text("\n".join([r"\documentclass{article}", r"\begin{document}"] +
        [f"源行 {line}" for line in range(3, 17)] + ["第17行：磁盘原样", r"\end{document}"]) + "\n", encoding="utf-8")
    body = "正文参见 \x60main.tex\x60，且有 $x^2$。\n\n| 示例 | 读数 |\n| --- | --- |\n| 代码 | \x60main.tex:17\x60 |\n| 对照 | 裸文字 main.tex:17 |\n"
    state = isolation / "state"
    notebooks = state / "ai" / "projects"
    notebooks.mkdir(parents=True)
    path = notebooks / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    path.write_text(json.dumps(dict(ActiveConversationId="old", Conversations=[
        dict(Id="old", Title="已有会话", Draft="保留草稿", Permission=0, Turns=[
            dict(Id="answer", Question="读源码", Answer=body, Segments=[
                dict(Id="answer-body", Kind="final", Text=body)])]),
        dict(Id="other", Title="另一会话", Draft="另一草稿", Permission=0)
    ]), ensure_ascii=False), encoding="utf-8")
    before = path.read_bytes()
    arguments = [str(args.probe.resolve())]
    if args.measure:
        arguments.append("--measure")
    subprocess.run(arguments, check=True, timeout=15, env=dict(
        os.environ, TEXEED_HOME=str(state), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()),
        TEXEED_PROBE_PROJECT=str(project), CFFIXED_USER_HOME=str(isolation)))
    assert path.read_bytes() == before, "Preview rewrote the notebook."
