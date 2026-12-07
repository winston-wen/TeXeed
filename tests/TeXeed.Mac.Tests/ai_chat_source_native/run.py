#!/usr/bin/env python3
"""Run AppKit source-link fixtures with only temporary source and history."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
from statistics import median

def exercise(bridge, probe, *, measure=False, window_geometry=False, kuma_fixture=False, stress_lines=0, capture=False):
    with tempfile.TemporaryDirectory(prefix="texeed-chat-source-") as folder:
        isolation = Path(folder).resolve()
        project = isolation / "project"
        project.mkdir()
        source = project / "main.tex"
        middle = [f"源行 {line}" for line in range(3, 17)]
        tail = []
        if window_geometry:
            middle[1] = "WIDE " + "abcdef0123456789 " * 40
            tail = [f"纵向滚动样本 {line}" for line in range(18, 122)]
        if stress_lines:
            tail = [f"% {line:06d} synthetic local long file " + ("alpha beta " * 8) for line in range(stress_lines)]
        if kuma_fixture:
            lines = [r"\documentclass{article}", r"\begin{document}", "Synthetic file opening.", "",
                     "% one more line", "% before target",
                     "% LINE SEVEN marker: range should select the first numbered line.",
                     "% LINE EIGHT marker: " + "alpha beta gamma delta epsilon " * 42, "% " + "x" * 1700,
                     "% LINE TEN marker after long lines."]
            lines.extend(f"% Tail source line {n}, local synthetic fixture only." for n in range(11, 79))
            lines.append(r"\end{document}")
            data = "\n".join(lines).encode("ascii")
            assert sha256(data).hexdigest() == "2f4f9b8fa142489367142b88674ba3fae58a7f83b904fb7291632bca1ea3a05d"
            source.write_bytes(data)
        else:
            source.write_text("\n".join([r"\documentclass{article}", r"\begin{document}"] +
                middle + ["第17行：磁盘原样"] + tail + [r"\end{document}"]) + "\n", encoding="utf-8")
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
        arguments = [str(probe.resolve())]
        if measure:
            arguments.append("--measure")
        if window_geometry:
            arguments.append("--window-geometry")
        if kuma_fixture:
            arguments.append("--kuma-fixture")
        if stress_lines:
            arguments.append("--stress-fixture")
        result = subprocess.run(arguments, check=True, timeout=20, text=True, capture_output=capture, env=dict(
            os.environ, TEXEED_HOME=str(state), TEXEED_MAC_BRIDGE=str(bridge.resolve()),
            TEXEED_PROBE_PROJECT=str(project), CFFIXED_USER_HOME=str(isolation)))
        assert path.read_bytes() == before, "Preview rewrote the notebook."
        return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("probe", type=Path)
    parser.add_argument("--measure", action="store_true")
    parser.add_argument("--window-geometry", action="store_true")
    parser.add_argument("--kuma-fixture", action="store_true")
    parser.add_argument("--stress-lines", type=int, default=0)
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--paired-output", type=Path)
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    if args.baseline_probe:
        if args.paired_output is None:
            parser.error("--baseline-probe requires --paired-output")
        observations = []
        choices = {"before": args.baseline_probe, "after": args.probe}
        for i in range(-1, args.pairs):
            pair = {}
            for role in (("before", "after") if i % 2 == 0 else ("after", "before")):
                output = exercise(args.bridge, choices[role], window_geometry=True, stress_lines=args.stress_lines, capture=True)
                pair[role] = json.loads(output.splitlines()[0])["timings"]
            if i >= 0:
                observations.append(pair)
        keys = ("elapsedMs", "heap", "visibleControls")
        summary = [{field: median(pair["after"][pos][field] - pair["before"][pos][field] for pair in observations)
            for field in keys} for pos in range(len(observations[0]["after"]))]
        detail = {"pairedMedian": summary, "pairs": observations}
        args.paired_output.parent.mkdir(parents=True, exist_ok=True)
        args.paired_output.write_text(json.dumps(detail, indent=2) + "\n")
        print(json.dumps(summary))
    else:
        exercise(args.bridge, args.probe, measure=args.measure, window_geometry=args.window_geometry, kuma_fixture=args.kuma_fixture,
                 stress_lines=args.stress_lines)


if __name__ == "__main__":
    main()
