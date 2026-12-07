#!/usr/bin/env python3
"""Reopen KUMA FlowDocument bookmarks and answer annotations at two AppKit widths."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import runpy
import shutil
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
BASE = runpy.run_path(str(HERE / "run.py"))
ROOT, SOURCE = BASE["ROOT"], BASE["SOURCE"]
ACCESS = """
extension AIWorkspaceView {
    func fixtureAnchor(id: String, kind: String) -> (AIReadingTextView, Int)? {
        if kind == "annotation" {
            return answerAnnotationLocations.first(where: { $0.id == id }).map { ($0.reader, $0.offset) }
        }
        let previous = bookmarkFlagTargets
        defer { bookmarkFlagTargets = previous; resolveBookmarkFlags() }
        bookmarkFlagTargets = previous.filter { $0.id == id }
        resolveBookmarkFlags()
        return bookmarkFlagLocations.first.map { ($0.reader, $0.offset) }
    }
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--probe", type=Path)
    parser.add_argument("--baseline-source", type=Path, help="Archive of the preceding source with the Swift package path intact")
    parser.add_argument("--baseline-probe", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--strict", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="legacy-anchors-", dir=args.output.resolve()))
    print(run, flush=True)
    data = json.loads((HERE / "legacy-anchors.json").read_text())
    source = data["markdown"]
    conversation = BASE["HISTORY"]["conversation"]("root", "跨平台分栏回源", hour=1, question="比较两列", answer=source,
                                                   draft="保留未发送草稿")
    turn = conversation["Turns"][0]
    turn.update(Id="columns-turn", Segments=[dict(Id="columns-answer", Kind="final", Text=source, CreatedAt=turn["SentAt"])])
    annotations, bookmarks, checks = [], [], []
    for index, capture in enumerate(data["anchors"]):
        identity = "%032x" % (index + 1)
        anchor = capture["anchor"]
        assert anchor["Revision"] == sha256(source.encode()).hexdigest().upper()
        if capture["kind"] == "annotation":
            annotations.append(dict(Id=identity, Title="AI 回答批注", Question="KUMA 合成批注",
                                    AnswerAnchor=anchor, ReferenceSelected=True))
        else:
            bookmarks.append(dict(Id=identity, Label=capture["target"], Anchor=anchor))
        checks.append(dict(id=identity, kind=capture["kind"], origin=capture["origin"], target=capture["target"]))
    conversation.update(Bookmarks=bookmarks, Entries=annotations)
    project = run / "project"
    store = BASE["HISTORY"]["seed"](run / "core", project, [conversation], "root")
    def build_probe(label, src):
        directory = run / label
        sources = directory / "adapted"
        shutil.copytree(src / SOURCE, sources)
        reader = sources / "AIWorkspaceView.swift"
        reader.write_text(reader.read_text() + ACCESS)
        return BASE["BUILD"](directory, sources, "probe", HERE / "LegacyAnchorProbe.swift")
    probe_file = args.probe.resolve() if args.probe else build_probe("candidate", ROOT)
    serialized = run / "targets.json"
    serialized.write_text(json.dumps(checks, ensure_ascii=False))
    env = dict(os.environ, TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), TEXEED_HOME=str(run / "core"))
    def capture(executable, stage, widths=None):
        case_env = env if widths is None else dict(env, TEXEED_ANCHOR_WIDTHS=widths)
        log = run / (stage + ".log")
        try:
            result = subprocess.run([executable, project, serialized], text=True, capture_output=True, env=case_env, timeout=45)
        except subprocess.TimeoutExpired as error:
            log.write_bytes((error.stdout or b"") + (error.stderr or b""))
            raise
        log.write_text(result.stdout + result.stderr)
        assert result.returncode == 0, result.stderr
        return json.loads(result.stdout)
    verified = capture(probe_file, "cross")
    summary = {}
    for width, samples in verified["anchors"].items():
        failures = [item for item in samples if item["expected"] != item["actual"]]
        summary[width] = {"same": len(samples) - len(failures), "failures": failures}
    pairs = []
    if args.pairs:
        old = args.baseline_probe.resolve() if args.baseline_probe else build_probe("baseline", args.baseline_source.resolve())
        for i in range(args.pairs):
            modes = [("before", old), ("after", probe_file)]
            if i % 2: modes.reverse()
            pairs.append({label: capture(executable, f"{i+1}-{label}", "876") for label, executable in modes})
    report = dict(anchors=summary, paint=verified["paint"], pairs=pairs)
    if pairs:
        report["pairedMedian"] = {key: median(p["after"]["paint"][0][key]-p["before"]["paint"][0][key] for p in pairs)
                                  for key in ("elapsedMs", "netHeap", "visibleControls")}
    (run / "summary.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    saved = json.loads(store.read_text())["Conversations"][0]
    assert saved["Draft"] == "保留未发送草稿" and saved["Turns"][0]["Segments"][0]["Text"] == source
    for key, original, anchor_key in (("Bookmarks", bookmarks, "Anchor"), ("Entries", annotations, "AnswerAnchor")):
        durable = {item["Id"]: item for item in saved[key]}
        assert len(durable) == len(original)
        for prior in original:
            current = durable[prior["Id"]][anchor_key]
            assert all(current[k] == v for k, v in prior[anchor_key].items()), (key, prior["Id"])
    print(json.dumps({k:v for k,v in report.items() if k!="pairs"}, ensure_ascii=False))
    if args.strict:
        assert not any(item["failures"] for item in summary.values()), summary


if __name__ == "__main__":
    main()
