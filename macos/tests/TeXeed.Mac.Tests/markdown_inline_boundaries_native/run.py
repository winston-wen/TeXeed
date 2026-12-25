#!/usr/bin/env python3
"""Exercise raw Markdown reveal and table escapes in a hidden AppKit SourceEditor."""
import argparse
import json
import os
from pathlib import Path
import runpy
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURES = {
    "escaped.md": "| A |\n|---|\n| \\*星号 |\n",
    "quote.md": "> ---\n> 引用正文\n\n末行\n",
    "rich.md": (
        "| A | B |\n|---|---|\n"
        "| \\[方括号\\] | **A\\_B** |\n"
        "| \\[方括号] | \\(x+1\\) |\n"
        "| `x\\|y` | a\\|b |\n"
        "| $\\alpha^2 + \\beta^2$ | $a\\|b$ |\n"
    ),
}


def prepare(folder):
    folder.mkdir()
    for name, source in FIXTURES.items():
        (folder / name).write_bytes(source.encode("utf-8"))


def verify_bridge(bridge, env):
    request = json.dumps(dict(command="markdownLayout", text=FIXTURES["rich.md"]))
    raw = subprocess.check_output([bridge], input=request, env=env, text=True, timeout=8)
    result = json.loads(raw)
    assert result["ok"], result
    rows = result["result"]["tables"][0]["rows"]
    # Paired backslashes introduce TeX. A single escaped opener remains literal.
    assert [(node["kind"], node["value"]) for node in rows[1][0]["inlines"]] == [("math", "方括号")]
    assert [node["kind"] for node in rows[2][0]["inlines"]] == ["hidden"]
    assert [(node["kind"], node["value"]) for node in rows[2][1]["inlines"]] == [("math", "x+1")]
    math = [node["value"] for cell in result["result"]["tables"][0]["rows"][-1]
            for node in cell["inlines"] if node["kind"] == "math"]
    assert math == [r"\alpha^2 + \beta^2", r"a\|b"], math


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/markdown-inline-boundaries/native")
    parser.add_argument("--probe", type=Path, help="Reuse an executable built with matching optimization settings")
    parser.add_argument("--optimized", action="store_true")
    parser.add_argument("--measure-pairs", type=int, default=0)
    parser.add_argument("--baseline", default="c03c820")
    parser.add_argument("--dotnet", default="dotnet")
    args = parser.parse_args()
    if args.measure_pairs < 0:
        parser.error("--measure-pairs must be nonnegative")
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="run-"))
    print("Evidence:", run, flush=True)
    fixture, home = run / "fixture", run / "home"
    prepare(fixture)
    home.mkdir()
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(run / "core"),
               TEXEED_MAC_BRIDGE=str(args.bridge.resolve()))
    verify_bridge(args.bridge.resolve(), env)
    build = runpy.run_path(str(HERE.parent / "markdown_live_native/run.py"))["build_probe"]
    build.__globals__["HERE"] = HERE
    flags = ("-O",) if args.optimized or args.measure_pairs else ()
    probe = args.probe or build(ROOT, run / "build", "Probe.swift", flags, foreground=False)

    def replay(binary, bridge, label, *flags):
        process = subprocess.run([binary, fixture, *flags],
                                 env=dict(env, TEXEED_MAC_BRIDGE=str(bridge.resolve())),
                                 timeout=45, text=True, capture_output=True)
        (run / f"{label}.log").write_text(process.stdout + process.stderr, encoding="utf-8")
        print(process.stdout + process.stderr, end="", flush=True)
        process.check_returncode()
        for name, source in FIXTURES.items():
            assert (fixture / name).read_bytes() == source.encode("utf-8"), name
        return json.loads(process.stdout)

    functional = replay(probe, args.bridge, "native")
    (run / "functional.json").write_text(json.dumps(functional, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    if not args.measure_pairs:
        return

    previous = run / "previous"
    previous.mkdir()
    archive = subprocess.check_output(["git", "archive", args.baseline, "src", "Directory.Build.props"], cwd=ROOT)
    subprocess.run(["tar", "-xf", "-", "-C", previous], input=archive, check=True)
    baseline_bridge = previous / "bridge"
    subprocess.run([args.dotnet, "build", "src/TeXeed.Mac.Bridge/TeXeed.Mac.Bridge.csproj", "-c", "Release",
                    "-r", "osx-arm64", "-o", baseline_bridge], check=True, cwd=previous)
    before = build(previous, run / "build-before", "Probe.swift", ("-O",), foreground=False)
    variants = [("before", before, baseline_bridge / "TeXeed.Mac.Bridge"), ("candidate", probe, args.bridge)]
    rows = []
    for index in range(args.measure_pairs + 1):
        order = variants if index % 2 == 0 else list(reversed(variants))
        for name, binary, bridge in order:
            reading = replay(binary, bridge, f"performance-{index}-{name}", "--measure")
            if index:
                rows.append(dict(reading, variant=name, pair=index))
    medians = {
        name: {key: median(row[key] for row in rows if row["variant"] == name)
               for key, value in rows[0].items() if type(value) in (int, float) and key != "pair"}
        for name, *_ in variants
    }
    report = dict(baseline=args.baseline, medians=medians, samples=rows)
    (run / "performance.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
