#!/usr/bin/env python3
"""Replay the Windows protected-link paragraph undo fixture through the Mac bridge."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile


REPO = Path(__file__).resolve().parents[2]
DEFAULT_BRIDGE = REPO / 'artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge'
CONVERSATION = 'main'
TURN = 'source-turn'
SEGMENT = 'source-answer'
LINKS = ('left-branch', 'right-branch')
COMPOSER = '主编辑框中尚未发送的草稿。'
PREVIOUS = '承接段。'
ORIGINAL = '命题甲与乙。'
STAGED = '命题甲中与乙。'
FORMULA = r'最后一段含 $A$，公式 \eqref{eq:receiving-party-selection-and-coefficient-rounding-after-wrap} 保留编号。'
ANSWER = '\n\n'.join(('开头。', PREVIOUS, ORIGINAL, '## 例子', FORMULA))


def seed(directory):
    project = directory / 'project'
    project.mkdir()
    home = directory / 'state'
    storage = home / 'ai/projects'
    storage.mkdir(parents=True)
    notebook = storage / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    branches = []
    for identity, quote in zip(LINKS, ('甲', '乙')):
        position = ANSWER.index(quote)
        anchor = dict(TurnId=TURN, SegmentId=SEGMENT, Offset=position, TextOffset=position,
                      Length=1, Quote=quote, Revision='original')
        branches.append(dict(Id=identity, Title=identity, ParentConversationId=CONVERSATION,
                             BranchAnchor=anchor, Draft=f'{quote}的追问草稿', Turns=[]))
    main = dict(Id=CONVERSATION, Title='原位整理', Draft=COMPOSER, Permission=0, Turns=[dict(
        Id=TURN, Question='整理这份原始回答。', Answer=ANSWER,
        Segments=[dict(Id=SEGMENT, Kind='final', Text=ANSWER)])])
    notebook.write_text(json.dumps(dict(ActiveConversationId=CONVERSATION, Conversations=[main, *branches]),
                                   ensure_ascii=False), encoding='utf-8')
    return project, home, notebook, branches


def text(value):
    return dict(kind='text', value=value)


def keep(index):
    return dict(kind='keep', value=str(index))


def paragraph(*parts):
    return dict(level=0, parts=parts)


def replace(row, *paragraphs):
    return dict(row=row, position='replace', paragraphs=paragraphs)


def run(bridge, directory):
    project, home, notebook, branches = seed(directory)
    invocation = [str(bridge)]
    if bridge.suffix == '.dll':
        invocation.insert(0, os.environ.get('DOTNET', 'dotnet'))
    env = dict(os.environ, TEXEED_HOME=str(home))

    def call(command, *, succeeds=True, **fields):
        request = dict(command=command, root=str(project), conversationId=CONVERSATION, turnId=TURN, **fields)
        process = subprocess.run(invocation, input=json.dumps(request, ensure_ascii=False), env=env, capture_output=True,
                                 text=True, check=True, timeout=20)
        response = json.loads(process.stdout)
        assert response['ok'] is succeeds, (command, response)
        return response['result'] if succeeds else response['error']

    def check_storage(snapshot, expected):
        assert snapshot['version'] == initial['version'] and snapshot['rows'] == initial['rows']
        assert snapshot['history'] == initial['history']
        recorded = json.loads(notebook.read_text(encoding='utf-8'))
        assert recorded['ActiveConversationId'] == CONVERSATION
        main, *stored_branches = recorded['Conversations']
        [turn] = main['Turns']
        assert main['Id'] == CONVERSATION and main['Draft'] == COMPOSER
        assert turn['Answer'] == ANSWER and turn['Segments'][0]['Text'] == ANSWER
        assert not turn.get('RevisionHistory'), 'Draft operations unexpectedly committed revision history'
        for branch, original in zip(stored_branches, branches, strict=True):
            assert branch['Id'] == original['Id'] and branch['Draft'] == original['Draft']
            assert all(branch['BranchAnchor'][key] == value for key, value in original['BranchAnchor'].items())
        rows = turn['UserRevisionDraft']['Rows']
        layout = [(row['Id'], row['Text'], [(link['Id'], link['Offset']) for link in row['Links']]) for row in rows]
        assert layout[0] == (intro, '开头。', [])
        assert layout[1:-2] == expected, layout
        assert [(row['Id'], row['Text']) for row in rows[-2:]] == [(example, '例子'), (formula, FORMULA)]
        assert [link['Id'] for row in rows for link in row['Links']] == list(LINKS)
        assert [(row['id'], row['text']) for row in snapshot['userDraft']['rows']] == [(row_id, body) for row_id, body, _ in layout]
        return rows

    initial_bytes = notebook.read_bytes()
    initial = call('aiRevision')
    assert initial['turnId'] == TURN and initial['draftFingerprint'] is None and initial['userDraft'] is None
    assert notebook.read_bytes() == initial_bytes
    intro, previous, target, example, formula = [row['id'] for row in initial['rows']]
    link_parts = [part for part in initial['rows'][2]['parts'] if part['kind'] == 'keep']
    assert [part['references'] for part in link_parts] == [[LINKS[0]], [LINKS[1]]]
    assert initial['rows'][2]['text'] == ORIGINAL
    assert [row['segmentId'] for row in initial['rows']] == [SEGMENT] * 5

    def change(command, **fields):
        return call(command, revisionVersion=initial['version'], **fields)

    left, right = LINKS
    previous_row = (previous, PREVIOUS, [])
    staged_row = (target, STAGED, [(left, 3), (right, 6)])
    escaped = replace(target, paragraph(text('命题甲'), keep(0), text('【ESC标记】与乙'), keep(1), text('。')))
    saved = change('aiRevisionDraft', revisionChanges=[escaped])
    check_storage(saved, [previous_row, (target, '命题甲【ESC标记】与乙。', [(left, 3), (right, 12)])])
    assert saved['undoState'] is None
    blurred = replace(target, paragraph(text('命题甲'), keep(0), text('【ESC标记】与乙'), keep(1), text('【失焦标记】。')))
    saved = change('aiRevisionDraft', revisionChanges=[blurred])
    check_storage(saved, [previous_row, (target, '命题甲【ESC标记】与乙【失焦标记】。', [(left, 3), (right, 12)])])
    assert saved['undoState'] is None

    staged = replace(target, paragraph(text('命题甲'), keep(0), text('中与乙'), keep(1), text('。')))
    split = replace(target, paragraph(text('命题甲'), keep(0), text('中')),
                    paragraph(text('与乙'), keep(1), text('。')))

    def split_between_links(before):
        result = change('aiRevisionDraft', revisionChanges=[split], revisionBeforeStructure=before)
        right_row = result['userDraft']['rows'][3]['id']
        assert right_row not in (intro, previous, target, example, formula)
        expected = [previous_row, (target, '命题甲中', [(left, 3)]), (right_row, '与乙。', [(right, 2)])]
        check_storage(result, expected)
        return result, expected

    def undo(operation, expected, *, after=None):
        assert operation['undoState'] and operation['draftFingerprint']
        restored = change('aiRevisionUndo', revisionUndoState=operation['undoState'],
                          revisionDraftFingerprint=(after or operation)['draftFingerprint'])
        assert restored['undoState'] is None
        rows = check_storage(restored, expected)
        reopened = call('aiRevision')
        assert reopened['draftFingerprint'] == restored['draftFingerprint'] and reopened['userDraft'] == restored['userDraft']
        assert check_storage(reopened, expected) == rows
        return restored

    split_result, _ = split_between_links([staged])
    staged_result = undo(split_result, [previous_row, staged_row])
    assert staged_result['draftFingerprint'] != saved['draftFingerprint'], 'Undo lost the edits staged just before Enter'

    split_result, split_rows = split_between_links([])
    joined = change('aiRevisionJoin', revisionJoinRowId=target)
    check_storage(joined, [previous_row, staged_row])
    restored_split = undo(joined, split_rows)
    undo(split_result, [previous_row, staged_row], after=restored_split)

    removed = change('aiRevisionDelete', revisionDeleteRowIds=[target])
    moved_rows = [(previous, PREVIOUS, [(left, 4), (right, 4)])]
    check_storage(removed, moved_rows)
    undo(removed, [previous_row, staged_row])

    forward = change('aiRevisionJoin', revisionJoinRowId=previous)
    check_storage(forward, [(previous, PREVIOUS + STAGED, [(left, 7), (right, 10)])])
    undo(forward, [previous_row, staged_row])

    removed = change('aiRevisionDelete', revisionDeleteRowIds=[target])
    check_storage(removed, moved_rows)
    newer_body = PREVIOUS + '另一窗口的整理。'
    newer = change('aiRevisionDraft', revisionChanges=[replace(previous, paragraph(text(PREVIOUS), keep(0), keep(1), text('另一窗口的整理。')))])
    newest_rows = [(previous, newer_body, [(left, 4), (right, 4)])]
    check_storage(newer, newest_rows)
    assert newer['draftFingerprint'] != removed['draftFingerprint']
    before_rejection = notebook.read_bytes()
    problem = change('aiRevisionUndo', succeeds=False, revisionUndoState=removed['undoState'],
                     revisionDraftFingerprint=removed['draftFingerprint'])
    assert '当前草稿已保留' in problem, problem
    assert notebook.read_bytes() == before_rejection, 'Stale structural undo rewrote the saved notebook'
    reopened = call('aiRevision')
    assert reopened['draftFingerprint'] == newer['draftFingerprint']
    check_storage(reopened, newest_rows)
    print('PASS staged unsaved split, backward and forward join, row deletion, structural undo and stale rejection')
    print('PASS both protected links, original answer and formula, main and branch drafts, and reload after each undo')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', nargs='?', type=Path, default=DEFAULT_BRIDGE)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='texeed-ai-revision-undo-') as temporary:
        run(args.bridge.resolve(), Path(temporary).resolve())
