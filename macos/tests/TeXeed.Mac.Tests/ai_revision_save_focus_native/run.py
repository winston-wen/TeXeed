#!/usr/bin/env python3
"""Trace actual Command-S routing in an isolated TeXeed document window."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path('src/TeXeed.Mac/Sources/TeXeedMac')
BUILD = runpy.run_path(str(HERE.parent / 'markdown_live_native/run.py'))['build_probe']
BUILD.__globals__['HERE'] = HERE


def build(output, revision=None):
    source = ROOT
    if revision:
        source = output / 'before-snapshot'
        source.mkdir()
        archive = subprocess.check_output(mac_history.archive(revision, SWIFT), cwd=ROOT)
        subprocess.run(['tar', '-xf', '-', '-C', source], input=archive, check=True)
    return BUILD(source, output / ('before' if revision else 'candidate'), 'Probe.swift', ('-O', '-j6'), foreground=False)


def fixture(work):
    project = work / 'project'
    project.mkdir(parents=True)
    tex = project / 'main.tex'
    tex.write_text('\\documentclass{article}\n\\begin{document}\nPreview before saving.\n\\end{document}\n')
    home, core = work / 'home', work / 'core'
    home.mkdir()
    books = core / 'ai' / 'projects'
    books.mkdir(parents=True)
    time = '2026-12-04T03:00:00Z'
    turns = []
    for key, question, answer in [('revision-target', '第一个合成问题', '待整理的原始回答。'),
                                  ('ordinary-reader', '另一个合成问题', '这一轮是普通阅读正文。')]:
        turns.append(dict(Id=key, Prompt=question, Question=question, Answer=answer,
                          CreatedAt=time, SentAt=time, AnsweredAt=time, EndedAt=time,
                          Incomplete=False, Segments=[dict(Id=key + '-body', Kind='final', Text=answer, CreatedAt=time)]))
    conversation = dict(Id='revision-save-focus', Title='保存焦点夹具', Draft='保留主输入框草稿', Permission=2,
                        UpdatedAt=time, LastSentAt=time, Turns=turns)
    # Foundation standardizes the project root before sending it to the bridge.
    root = str(project.resolve())
    if root.startswith('/private/tmp/'):
        root = root.removeprefix('/private')
    path = books / (sha256(root.upper().encode()).hexdigest().upper() + '.json')
    path.write_text(json.dumps(dict(ActiveConversationId=conversation['Id'], Conversations=[conversation]), ensure_ascii=False))
    return tex, path, home, core


def trial(binary, work, bridge, mode, *, baseline=False, resume=False, observe=False, real_pointer=False):
    tex, notebook, home, core = fixture(work)
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))
    flags = (['--baseline'] if baseline else []) + (['--resume'] if resume else []) + (['--observe'] if observe else [])
    if real_pointer:
        flags.append('--real-pointer')
    call = subprocess.run([binary, '--probe', tex, mode, notebook, *flags], env=env, capture_output=True, text=True, timeout=60)
    (work / 'native.log').write_text(call.stdout + call.stderr)
    if call.returncode:
        raise RuntimeError(call.stdout + call.stderr)
    return json.loads(call.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bridge', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=ROOT / 'artifacts/macos-revision-save-focus')
    parser.add_argument('--baseline')
    parser.add_argument('--baseline-probe', type=Path)
    parser.add_argument('--candidate-probe', type=Path)
    parser.add_argument('--modes', nargs='+', choices=('pdf', 'pdf-footer', 'pdf-footer-control', 'pdf-tab', 'reader', 'composer', 'source', 'revision',
                                 'revision-control', 'escape', 'escape-control'),
                        default=('pdf', 'pdf-footer', 'pdf-footer-control', 'pdf-tab', 'reader', 'composer', 'source', 'revision',
                                 'revision-control', 'escape', 'escape-control'))
    parser.add_argument('--pairs', type=int, default=0)
    parser.add_argument('--resume', action='store_true')
    parser.add_argument('--observe', action='store_true', help='Record the actual target of a save without assuming its route')
    parser.add_argument('--real-pointer', action='store_true', help='Briefly activate a transparent window for the reader and composer clicks')
    args = parser.parse_args()
    if args.pairs and not (args.baseline or args.baseline_probe):
        parser.error('paired measurements require a baseline')
    if args.resume and (args.pairs or args.baseline or args.baseline_probe or set(args.modes) != {'pdf'}):
        parser.error('the resume trace needs only the candidate PDF scenario')
    if args.real_pointer and not set(args.modes).issubset({'reader', 'composer'}):
        parser.error('the active-window pointer trace supports --modes reader composer')
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='save-focus-', dir=args.output.resolve()))
    print('Evidence:', output, flush=True)
    candidate = args.candidate_probe or build(output)
    before = args.baseline_probe or (build(output, args.baseline) if args.baseline else None)
    bridge = args.bridge.resolve(strict=True)
    versions = [('baseline', before), ('candidate', candidate)] if before else [('candidate', candidate)]
    evidence = dict(bridgeSHA256=sha256(bridge.read_bytes()).hexdigest(), baseline=args.baseline, results={})
    for mode in args.modes:
        samples = []
        for index in range(args.pairs + 1):
            variants = versions[::-1] if index % 2 else versions
            results = {label: trial(binary, output / f'{mode}-{index}-{label}', bridge, mode,
                                    baseline=label == 'baseline', resume=args.resume, observe=args.observe, real_pointer=args.real_pointer)
                       for label, binary in variants}
            print('PASS', mode, index, results, flush=True)
            if not args.pairs or index:
                samples.append(results)
        evidence['results'][mode] = samples
    (output / 'observations.json').write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
