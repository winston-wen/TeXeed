#!/usr/bin/env python3
"""Exercise the Mac ACP client, process isolation, and durable notebook handoff."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
from queue import Queue
import shutil
import subprocess
import tempfile
from threading import Thread
import time


FIXTURE = Path(__file__).with_name('fixtures') / 'agy_acp.py'


def verify(bridge, directory, real_cli):
    project = directory / 'project'
    project.mkdir()
    private = project / 'private.tex'
    private.write_text('PROJECT_PRIVATE_MARKER\n')
    core = directory / 'state'
    book_dir = core / 'ai' / 'projects'
    book_dir.mkdir(parents=True)
    notebook = book_dir / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    fixture_dir = directory / 'CLI with spaces'
    fixture_dir.mkdir()
    (directory / 'unrelated-private.txt').write_text('OUTSIDE_PRIVATE_MARKER')
    fake = Path(shutil.copy2(FIXTURE, fixture_dir / 'agy-fixture'))
    unauth = Path(shutil.copy2(FIXTURE, fixture_dir / 'auth-required'))
    home = directory / 'cli-home'
    home.mkdir()
    env = dict(os.environ, TEXEED_HOME=str(core), HOME=str(home), CFFIXED_USER_HOME=str(home))
    profile = dict(id='agy', name='AGY fixture', kind='agy', baseUrl='', executablePath=str(fake),
                   model='', reasoningEffort='')
    source = dict(Id='source', Title='显式 TeX 选区', Question='说明这行', EntryKind='reference',
                  Sources=[dict(File='private.tex', StartLine=1, EndLine=1, Offset=0, Text='只送这一段', Revision='fixture')])
    old_attachment = dict(Id='old-attachment', Title='旧附件', EntryKind='attachment',
                          Files=[dict(Name='private.tex', MimeType='text/plain', Base64='OLD_ATTACHMENT_BASE64_MARKER')])
    seed = dict(ActiveConversationId='one', Conversations=[
        dict(Id='one', Title='Current', Draft='尚未发送', Permission=0, Entries=[source],
             Turns=[dict(Id='old', Question='先前提问', Answer='先前可见答复', Incomplete=False,
                         SentAnnotations=[old_attachment])],
             FutureNotebookField=dict(keep=True)),
        dict(Id='branch', Title='Branch', Draft='别的草稿', ParentConversationId='one',
             InheritedTurns=[dict(Id='inherited', Question='上游提问', Answer='上游快照', Incomplete=False)]),
    ])
    notebook.write_text(json.dumps(seed, ensure_ascii=False))

    def request(command, **fields):
        return json.dumps(dict(command=command, root=str(project), conversationId='one',
                               preserveActiveConversation=True) | fields, ensure_ascii=False)

    def call(command, *, ok=True, **fields):
        run = subprocess.run([bridge], input=request(command, **fields), env=env, text=True,
                             capture_output=True, check=True, timeout=45)
        json_lines = [json.loads(line) for line in run.stdout.splitlines()]
        assert json_lines[-1]['ok'] == ok, (command, json_lines, run.stderr)
        if fields.get('stream'):
            return json_lines
        return json_lines[-1]['result' if ok else 'error']

    def current(book):
        return next(item for item in book['conversations'] if item['id'] == 'one')

    first = dict(id='responses', name='Original', kind='responses', baseUrl='http://127.0.0.1:1/v1',
                 model='original', reasoningEffort='')
    assert call('aiConfigure', aiProfile=first)['activeProfileId'] == 'responses'
    assert call('aiConfigure', aiProfile=profile)['activeProfileId'] == 'responses'
    assert '绝对路径' in call('aiCheckAgy', ok=False, aiProfile=profile | dict(executablePath='relative/agy'))
    assert 'agy' in call('aiCheckAgy', ok=False, aiProfile=profile | dict(executablePath=str(fixture_dir / 'missing')))
    error = call('aiCheckAgy', ok=False, aiProfile=profile | dict(executablePath=str(unauth)))
    assert 'acp --login' in error and '尚未登录' in error, error
    assert call('aiCheckAgy', aiProfile=profile) is True
    if real_cli:
        error = call('aiCheckAgy', ok=False, aiProfile=profile | dict(executablePath=str(real_cli)))
        assert 'acp --login' in error and '尚未登录' in error, error
    call('aiConfigure', aiProfile=profile | dict(executablePath=str(unauth)))
    error = call('aiActivate', ok=False, profileId='agy', activateProfile=True)
    assert 'acp --login' in error and '尚未登录' in error, error
    assert call('aiProfiles')['activeProfileId'] == 'responses'
    call('aiConfigure', aiProfile=profile)
    assert call('aiActivate', profileId='agy', activateProfile=True)['activeProfileId'] == 'agy'
    catalog = call('aiModels', profileId='agy', syncActiveModelDefaults=True)
    assert catalog['profile']['model'] == 'agy-fixture', catalog
    assert catalog['profile']['executablePath'] == str(fake)
    assert [model['id'] for model in catalog['models']] == ['agy-fixture', 'agy-alternate']
    assert catalog['models'][0]['reasoningEfforts'] == ['low', 'high'], catalog
    assert 'bearer-not-for-cli' not in json.dumps(call('aiModels', profileId='agy', bearer='bearer-not-for-cli'))

    text = 'check-model-and-context'
    call('aiDraft', text=text)
    frames = call('aiSend', stream=True, text=text, model='agy-alternate', reasoningEffort='high')
    assert frames[0]['event'] == 'accepted', frames
    assert [frame['text'] for frame in frames if frame['event'] == 'delta'] == ['测试答案：', '行内公式 $x^2$'], frames
    turn = current(frames[-1]['result'])['turns'][-1]
    assert not turn['incomplete'] and turn['answer'] == '测试答案：行内公式 $x^2$', turn
    saved = json.loads(notebook.read_text())
    main = saved['Conversations'][0]
    assert main['Draft'] == '' and main['FutureNotebookField'] == dict(keep=True)
    assert main['Turns'][0]['SentAnnotations'][0]['Files'][0]['Base64'] == 'OLD_ATTACHMENT_BASE64_MARKER'
    assert saved['Conversations'][1]['Draft'] == '别的草稿'
    assert saved['Conversations'][1]['InheritedTurns'][0]['Answer'] == '上游快照'
    branch = call('aiSend', conversationId='branch', text='check-branch-snapshot')
    assert branch['conversations'][1]['turns'][-1]['answer'] == turn['answer']

    secure = current(call('aiSend', text='check-acp-permissions'))['turns'][-1]
    assert secure['answer'] == turn['answer'] and private.read_text() == 'PROJECT_PRIVATE_MARKER\n', secure

    failed = current(call('aiSend', text='stop-agent-with-error'))['turns'][-1]
    assert failed['answer'] == '中止前的文字' and failed['incomplete'] and failed['canRetry'], failed
    assert failed['endReason'] == 'program'
    assert 'fixture failure' not in json.dumps(failed), 'Raw protocol errors must not leak to history'
    call('aiDraft', text='new draft while retrying')
    retried = current(call('aiSend', turnId=failed['id'], model='agy-alternate'))
    assert retried['turns'][-1]['id'] == failed['id'] and retried['turns'][-1]['answer'] == turn['answer']
    assert retried['draft'] == 'new draft while retrying'

    call('aiDraft', text='ordinary queue fixture')
    queued = current(call('aiQueue', queueAction='enqueue', text='ordinary queue fixture'))['followUps']['items'][0]
    call('aiDraft', text='new draft while queue sends')
    done = current(call('aiDispatchQueued', queueItemId=queued['id']))
    assert not done['followUps']['items'] and done['turns'][-1]['answer'] == turn['answer']
    assert done['draft'] == 'new draft while queue sends'

    call('aiDraft', text='text plus attachment')
    call('aiAttachmentAdd', attachments=[dict(kind='upload', path=str(private))])
    before = notebook.read_bytes()
    error = call('aiSend', ok=False, text='text plus attachment')
    assert '附件' in error and notebook.read_bytes() == before, error
    assert current(call('aiNotebook'))['draft'] == 'text plus attachment'
    assert len(current(call('aiNotebook'))['attachments']) == 1
    assert private.read_text() == 'PROJECT_PRIVATE_MARKER\n'

    with subprocess.Popen([bridge], text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env=env) as process:
        process.stdin.write(request('aiSend', stream=True, conversationId='branch', text='cancel-this-fixture'))
        process.stdin.close()
        output = Queue()
        reader = Thread(target=lambda: [output.put(line) for line in process.stdout], daemon=True)
        reader.start()
        try:
            while True:
                frame = json.loads(output.get(timeout=25))
                if frame['event'] == 'delta':
                    agent_pid = int(frame['text'].removeprefix('PID '))
                    process.terminate()
                    break
            assert process.wait(timeout=15) == 0, process.stderr.read()
        finally:
            if process.poll() is None:
                process.kill()
            reader.join(2)
    saved = call('aiNotebook', conversationId='branch')['conversations'][1]['turns'][-1]
    assert saved['endReason'] == 'user' and saved['canRetry'] and saved['answer'].startswith('PID '), saved
    for _ in range(30):
        try:
            os.kill(agent_pid, 0)
        except ProcessLookupError:
            break
        time.sleep(.05)
    else:
        raise AssertionError('ACP process survived cancellation')

    assert call('aiDeleteProfile', profileId='agy')['activeProfileId'] is None
    assert fake.exists() and private.read_text() == 'PROJECT_PRIVATE_MARKER\n'
    assert current(call('aiNotebook'))['draft'] == 'text plus attachment'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bridge', required=True, type=Path)
    parser.add_argument('--unauthenticated-real-cli', type=Path, help='Smoke-test this binary using a clean HOME')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='texeed-acp-bridge-') as work:
        verify(args.bridge.resolve(strict=True), Path(work).resolve(), args.unauthenticated_real_cli)
    print('PASS ACP settings, catalog, stream, context, permissions, draft and cancellation')
