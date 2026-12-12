"""Traverse the WPF hundred-turn fixture with actual AppKit scroll events."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

from run import STAMP, build, ROOT, SOURCE, fixture
from hashlib import sha256


def trial(probe, bridge, folder):
    project = folder / "project"
    home = folder / "home"
    core = folder / "core"
    home.mkdir()
    project.mkdir()
    store = core / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    store.parent.mkdir(parents=True)
    data = fixture("turn-01", 0, 0)
    turns = []
    for i in range(1, 101):
        para = (f"第{i}轮正文。" + "先读原文再核对每段推导。记录观测到的位置，比较前后两次的结果，并说明这个结论需要哪些条件。" * 5)[:200]
        text = "\n\n".join([para] * 5)
        turns.append(dict(Id=f"turn-{i:02}", Question=f"请说明第{i}轮的推导。", Answer=text, CreatedAt=STAMP,
                          SentAt=STAMP, AnsweredAt=STAMP,
                          Segments=[dict(Id=f"answer{i}", Kind="final", Text=text, CreatedAt=STAMP)]))
    data["Conversations"][0]["Turns"] = turns
    store.write_text(json.dumps(data, ensure_ascii=False))
    result = subprocess.run([probe, project, "860", "0", "hundred"], text=True, capture_output=True, timeout=120,
                            env=dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home),
                                     TEXEED_MAC_BRIDGE=str(bridge.resolve())))
    (folder / "probe.log").write_text(result.stderr)
    if result.returncode:
        raise RuntimeError(result.stderr[-1200:])
    saved = json.loads(store.read_bytes())["Conversations"][0]
    assert saved["Draft"] == "保留未发送的文字" and not any(t.get("Collapsed") for t in saved["Turns"])
    sample = json.loads(result.stdout.splitlines()[-1])
    (folder / "sample.json").write_text(json.dumps(sample, ensure_ascii=False, indent=2) + "\n")
    for key in ("down", "up"):
        times = sorted(sample[key]["inputMs"])
        print(key, len(times), "P95 ms", times[int(len(times)*.95)], "settled", sample[key]["settledMs"], flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    folder = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="hundred-"))
    print(folder, flush=True)
    trial(args.probe or build(folder, ROOT / SOURCE, "candidate"), args.bridge, folder)
