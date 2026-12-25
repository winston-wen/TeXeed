"""Replay the WPF paragraph-44 revision in a native AppKit window."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def build(sources, output):
    contents = output / 'RevisionViewportProbe.app' / 'Contents'
    binary = contents / 'MacOS' / 'RevisionViewportProbe'
    binary.parent.mkdir(parents=True)
    fonts = contents / 'Resources/Assets/Fonts'
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / 'src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf', fonts)
    for name in ('Noto-COLRv1.ttf', 'TeXeedEmojiPreview.ttf', 'TeXeedTwemojiVector.ttf'):
        shutil.copy2(ROOT / 'prototypes/ai-chat-v02/fonts' / name, fonts)
    emoji = contents / 'Resources/Assets/Emoji'
    emoji.mkdir(parents=True)
    shutil.copy2(ROOT / 'src/TeXeed.App/Assets/Emoji/index.json', emoji)
    (contents / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier='org.texeed.RevisionViewportProbe',
        CFBundleExecutable='RevisionViewportProbe', CFBundlePackageType='APPL')))
    sources = [str(file) for file in sorted(sources.glob('*.swift')) if file.name != 'AppDelegate.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-O', '-whole-module-optimization',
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



def navigation_fixture(directory):
    project = directory / 'project'
    project.mkdir()
    home = directory / 'state'
    notebooks = home / 'ai' / 'projects'
    notebooks.mkdir(parents=True)
    notebook = notebooks / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    wrapped = ('This paragraph wraps across several lines in a narrow reading pane. Check that going down moves inside '
               'the paragraph until the final displayed line, then switches to the following paragraph.')
    answer = '\n\n'.join(('起始段。', '承接段。', wrapped, '下一段。', '$$E=mc^2$$', '公式后。',
                            '| 项目 | 数值 |\n| --- | --- |\n| A | 1 |', '表格后。'))
    turn = dict(Id='navigation', Question='逐段导航', Answer=answer,
                Segments=[dict(Id='source', Kind='final', Text=answer)])
    offset = answer.index('承接段。')
    anchor = dict(TurnId='navigation', SegmentId='source', Offset=offset, TextOffset=offset,
                  Length=4, Quote='承接段。', Revision='original')
    result = dict(ActiveConversationId='main', Conversations=[
        dict(Id='main', Title='按显示行导航', Draft='保留', Permission=0, Turns=[turn]),
        dict(Id='branch', Title='原有追问', ParentConversationId='main', BranchAnchor=anchor, Turns=[])])
    notebook.write_text(json.dumps(result, ensure_ascii=False))
    return project, home, notebook, answer


def recovery_fixture(directory, *, locked_row=False):
    project, home, notebook, _ = fixture(directory)
    book = json.loads(notebook.read_text())
    conversation = book["Conversations"][0]
    answer = "第一段原文。\n\n第二段原文。"
    if locked_row:
        answer += "\n\n| 只读列 |\n| --- |\n| 保留 |"
    conversation["Turns"] = [
        dict(Id="target", Question="整理两段", Answer=answer),
        dict(Id="other", Question="另一轮", Answer="其他轮次保持原样。"),
    ]
    notebook.write_text(json.dumps(book, ensure_ascii=False))
    return project, home, notebook


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix='revision-', dir=args.output.resolve()))
    print(f'Evidence: {directory}', flush=True)
    binary = args.binary or build(args.sources, directory)
    if args.recovery:
        project, home, notebook = recovery_fixture(directory, locked_row=args.recovery == "retire")
    elif args.structure:
        bridge_fixture = runpy.run_path(str(HERE.parent / 'ai_revision_undo_bridge.py'))
        project, home, notebook, branches = bridge_fixture['seed'](directory)
    elif args.navigation or args.menus:
        project, home, notebook, answer = navigation_fixture(directory)
    else:
        project, home, notebook, paragraphs = fixture(directory)
    env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(args.bridge.resolve()), CFFIXED_USER_HOME=str(home))
    invocation = [binary, project, directory]
    if args.recovery:
        gate = directory / "gate"
        gate.mkdir()
        wrapper = gate / "bridge"
        shutil.copy2(HERE / "recovery_gate.py", wrapper)
        wrapper.chmod(0o700)
        env.update(TEXEED_REVISION_TEST_GATE=str(gate), TEXEED_REVISION_TEST_BRIDGE=env["TEXEED_MAC_BRIDGE"],
                   TEXEED_MAC_BRIDGE=str(wrapper))
        invocation.extend(("--recovery", args.recovery))
        if args.observe_recovery:
            invocation.append('--observe-recovery')
    if args.baseline:
        invocation.append('--baseline')
    if args.escape:
        invocation.append('--escape')
    if args.measure:
        invocation.append('--measure')
    if getattr(args, 'trace_layout', False):
        invocation.append('--trace-layout')
    if getattr(args, 'bottom_split', False):
        invocation.append('--bottom-split')
    if args.structure:
        invocation.append('--structure')
    if args.navigation:
        invocation.append('--navigation')
    if args.menus:
        invocation.append('--menus')
    subprocess.run(invocation, env=env, timeout=60, check=True)
    book = json.loads(notebook.read_text())
    saved = book['Conversations'][0]
    if args.recovery:
        target, other = saved["Turns"]
        desired = ["第一段修改保留。", "第二段修改再继续。"]
        assert saved["Draft"] == "保留主编辑框草稿"
        if args.recovery == "cross":
            if not args.observe_recovery:
                assert target['Answer'] == '甲轮的新稿。\n\n第二段原文。' and not target.get('UserRevisionDraft')
                assert other['Answer'] == '乙轮的新稿。'
                assert [row['Text'] for row in other['UserRevisionDraft']['Rows']] == ['乙轮的新稿。留']
                assert all([revision['Author'] for revision in turn['RevisionHistory']] == ['ai', 'user'] for turn in (target, other))
            print((directory / 'cross-turn-metrics.json').read_text())
            return directory
        assert other["Answer"] == "其他轮次保持原样。" and not other.get("RevisionHistory")
        if args.recovery == "commit":
            observed = target["Answer"].split("\n\n")
            assert [revision["Author"] for revision in target["RevisionHistory"]] == ["ai", "user"]
            assert not target.get("UserRevisionDraft")
        else:
            assert target["Answer"].startswith("第一段原文。\n\n第二段原文。")
            observed = [row["Text"] for row in target["UserRevisionDraft"]["Rows"][:2]]
            assert not target.get("RevisionHistory")
        if not args.observe_recovery:
            assert observed == desired, (observed, desired)
        return directory
    if args.navigation or args.menus:
        [turn] = saved['Turns']
        assert turn['Answer'] == answer and not turn.get('UserRevisionDraft') and not turn.get('RevisionHistory')
        assert saved['Draft'] == '保留'
        return
    if args.structure:
        [turn] = saved['Turns']
        assert turn['Answer'] == bridge_fixture['ANSWER'] and not turn.get('RevisionHistory')
        assert saved['Draft'] == bridge_fixture['COMPOSER']
        assert [branch['Draft'] for branch in book['Conversations'][1:]] == [branch['Draft'] for branch in branches]
        rows = turn['UserRevisionDraft']['Rows']
        assert rows[1]['Text'] == bridge_fixture['PREVIOUS'] and not rows[1]['Links']
        assert rows[2]['Text'] == bridge_fixture['STAGED']
        assert [(link['Id'], link['Offset']) for link in rows[2]['Links']] == list(zip(bridge_fixture['LINKS'], (3, 6), strict=True))
        return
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
    parser.add_argument('--structure', action='store_true')
    parser.add_argument('--navigation', action='store_true')
    parser.add_argument('--menus', action='store_true', help='Exercise revision context commands, submenu and protected rows')
    parser.add_argument('--measure', action='store_true', help='Measure UI without screenshot drawing between operations')
    parser.add_argument('--trace-layout', action='store_true', help='Record geometry even when replaying a version with a known drift')
    parser.add_argument('--bottom-split', action='store_true', help='Split a paragraph next to the bottom of the reading area')
    parser.add_argument('--recovery', choices=('commit', 'switch', 'retire', 'cross'))
    parser.add_argument('--observe-recovery', action='store_true', help='Allow historical builds to record a lost paragraph')
    run(parser.parse_args())
