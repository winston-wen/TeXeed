"""Replay the WPF paragraph-44 revision in a native AppKit window."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def build(sources, output):
    contents = output / 'RevisionViewportProbe.app' / 'Contents'
    binary = contents / 'MacOS' / 'RevisionViewportProbe'
    binary.parent.mkdir(parents=True)
    (contents / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier='org.texeed.RevisionViewportProbe',
        CFBundleExecutable='RevisionViewportProbe', CFBundlePackageType='APPL')))
    sources = [str(file) for file in sorted(sources.glob('*.swift')) if file.name != 'AppDelegate.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-O',
                    *sources, str(HERE / 'Probe.swift'), '-o', binary], check=True)
    return binary


def fixture(directory):
    project = directory / 'project'
    project.mkdir()
    home = directory / 'state'
    notebooks = home / 'ai' / 'projects'
    notebooks.mkdir(parents=True)
    notebook = notebooks / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    paragraphs = [f'第 {index} 段　这段话用来核对长回答编辑时的阅读位置。' for index in range(1, 71)]
    turns = [dict(Id=f'turn-{index}', Question=f'第 {index} 轮', Answer='邻近的简短回答。') for index in range(40)]
    turns[17].update(Question='这份整理有什么变化？', Answer='\n\n'.join(paragraphs))
    notebook.write_text(json.dumps(dict(ActiveConversationId='main', Conversations=[dict(
        Id='main', Title='长回答整理', Draft='保留主编辑框草稿', Permission=0, Turns=turns)]), ensure_ascii=False))
    return project, home, notebook, paragraphs


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix='revision-', dir=args.output.resolve()))
    print(f'Evidence: {directory}', flush=True)
    binary = args.binary or build(args.sources, directory)
    project, home, notebook, paragraphs = fixture(directory)
    env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), CFFIXED_USER_HOME=str(home))
    invocation = [binary, project, directory]
    if args.baseline:
        invocation.append('--baseline')
    if args.escape:
        invocation.append('--escape')
    if args.measure:
        invocation.append('--measure')
    subprocess.run(invocation, env=env, timeout=60, check=True)
    saved = json.loads(notebook.read_text())['Conversations'][0]
    turn = saved['Turns'][17]
    expected = '\n\n'.join(paragraphs[:43] + [paragraphs[43] + '已校对。'] + paragraphs[44:])
    assert saved['Draft'] == '保留主编辑框草稿' and len(saved['Turns']) == 40
    assert turn['Answer'] == expected
    assert [revision['Author'] for revision in turn['RevisionHistory']] == ['ai', 'user']
    print((directory / 'metrics.json').read_text())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bridge', required=True, type=Path)
    parser.add_argument('--sources', default=ROOT / 'src/TeXeed.Mac/Sources/TeXeedMac', type=Path)
    parser.add_argument('--output', default=ROOT / 'artifacts/ai-revision-viewport-native', type=Path)
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--baseline', action='store_true')
    parser.add_argument('--escape', action='store_true')
    parser.add_argument('--measure', action='store_true', help='Measure UI without screenshot drawing between operations')
    run(parser.parse_args())
