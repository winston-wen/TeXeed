"""Run live steering against deterministic loopback responses, including a preserved host tool result."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
from queue import Queue
import subprocess
import tempfile
from threading import Event, Thread
from time import monotonic

from loopback_server import LoopbackServer


def encoded(value):
    return json.dumps(value, ensure_ascii=False).encode()


def sse(value):
    return b'data: ' + encoded(value) + b'\n\n'


def text(value):
    return dict(type='message', role='assistant', content=[dict(type='output_text', text=value)])


def done(*items):
    return sse(dict(type='response.completed', response=dict(output=items)))


def tool(identifier, filename):
    return dict(type='function_call', id=identifier, call_id=identifier, name='project.create_source',
                arguments=json.dumps(dict(file=filename, content='isolated fixture content\n')))


def content(event, value):
    if isinstance(event, dict):
        return any(content(item, value) for item in event.values())
    if isinstance(event, list):
        return any(content(item, value) for item in event)
    return isinstance(event, str) and value in event


def verify(bridge, mode):
    with tempfile.TemporaryDirectory(prefix='texeed-steering-proof-') as temporary:
        check(bridge, mode, Path(temporary).resolve())


def check(bridge, mode, folder):
    root = folder / 'project'
    root.mkdir()
    source = root / 'main.tex'
    source.write_text('frozen excerpt\n')
    upload = root / 'evidence.txt'
    upload.write_text('uploaded note')
    home = folder / 'home'
    store = home / 'ai' / 'projects'
    store.mkdir(parents=True)
    notebook = store / (sha256(str(root).upper().encode()).hexdigest().upper() + '.json')
    notebook.write_text(json.dumps(dict(ActiveConversationId='one', Conversations=[
        dict(Id='one', Title='Steering fixture'), dict(Id='two', Title='Isolated', Draft='leave other draft'),
    ])))
    env = dict(os.environ, TEXEED_HOME=str(home))
    mailbox = folder / 'TeXeed-project-tools-0123456789abcdef0123456789abcdef'
    mailbox.mkdir(mode=0o700)
    seen = []
    release = Event()

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            index = len(seen)
            seen.append(payload)
            try:
                if index == 0 and mode != 'project':
                    self.send_response(200)
                    self.send_header('Content-Type', 'text/event-stream')
                    self.end_headers()
                    self.wfile.write(sse(dict(type='response.output_text.delta', delta='part before steering')))
                    self.wfile.flush()
                    release.wait(timeout=12)
                    return
                if index == 0:
                    body = done(tool('first-tool', 'completed.tex'), tool('second-tool', 'skipped.tex'))
                elif mode == 'unknown':
                    body = sse(dict(type='response.output_text.delta', delta='received no terminal event'))
                elif mode == 'project' and index == 2:
                    body = done(text('已保留完成的项目工具，按引导结束本轮。'))
                else:
                    body = done(text('continued answer'))
                self.send_response(200)
                self.send_header('Content-Type', 'text/event-stream')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    server = LoopbackServer(Responses)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()

    def call(command, expected=True, **args):
        request = dict(command=command, root=str(root), conversationId='one', preserveActiveConversation=True) | args
        completed = subprocess.run(bridge, input=encoded(request), capture_output=True, env=env, timeout=12)
        assert completed.returncode == 0, (command, completed.stderr.decode())
        reply = json.loads(completed.stdout)
        assert reply['ok'] == expected, reply
        return reply.get('result') if expected else reply.get('error')

    def active(snapshot):
        return next(item for item in snapshot['conversations'] if item['id'] == 'one')

    def steer(value, channel):
        call('aiDraft', text=value)
        return active(call('aiQueue', queueAction='steer', text=value, activeSource='live.md', turnId=channel['id'], steeringChannel=channel['text']))

    process = None
    try:
        profile = dict(id='loopback', name='Fixture', kind='responses', model='test', reasoningEffort='',
                       baseUrl=f'http://127.0.0.1:{server.server_port}/v1')
        call('aiConfigure', aiProfile=profile, activateProfile=True)
        call('aiPermission', permission='fullAccess')
        payload = dict(command='aiSend', root=str(root), conversationId='one', text='original question', stream=True)
        if mode == 'project':
            payload['projectToolMailbox'] = str(mailbox)
        process = subprocess.Popen(bridge, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        process.stdin.write(encoded(payload))
        process.stdin.close()
        frames = Queue()

        def read():
            for line in process.stdout:
                frames.put(json.loads(line))
            frames.put(None)

        reader = Thread(target=read, daemon=True)
        reader.start()
        recorded = []
        lease = None
        project_events = []

        def next_event():
            event = frames.get(timeout=max(0.1, deadline - monotonic()))
            assert event is not None, (recorded, process.stderr.read().decode())
            recorded.append(event)
            return event

        def reply_tool(event, reply):
            staged = mailbox / (event['id'] + '.tmp')
            staged.write_bytes(encoded(reply))
            staged.rename(mailbox / (event['id'] + '.json'))

        deadline = monotonic() + 16
        while True:
            event = next_event()
            if event['event'] == 'steeringReady':
                lease = event
            if event['event'] == 'delta' and 'part before steering' in event.get('text', ''):
                assert lease is not None
                break
            if event['event'] == 'projectTool':
                proposed = json.loads(event['text'])
                project_events.append(proposed['name'])
                if proposed['name'] == 'list':
                    reply_tool(event, dict(ok=True, text='main.tex'))
                    continue
                assert proposed['name'] == 'create' and proposed['relative'] == 'completed.tex', proposed
                call('aiProjectCreate', path=proposed['relative'], text=proposed['content'])
                assert lease is not None
                break
            assert event['event'] != 'result', recorded

        unrelated = call('aiQueue', expected=False, conversationId='two', queueAction='steer', text='leave other draft',
                         turnId=lease['id'], steeringChannel=lease['text'])
        assert '不符' in unrelated and call('aiNotebook')['conversations'][1]['draft'] == 'leave other draft'

        if mode == 'project':
            call('aiDraft', text='stop future tools')
            waiting = active(call('aiQueue', queueAction='enqueue', text='stop future tools', activeSource='queued.tex'))
            ordinary, = waiting['followUps']['items']
            assert ordinary['kind'] == 'queue'
            call('aiDraft', text='draft kept when converting an existing item')
            converted = active(call('aiQueue', queueAction='convert', queueItemId=ordinary['id'], turnId=lease['id'], steeringChannel=lease['text']))
            assert converted['draft'] == 'draft kept when converting an existing item'
            assert converted['followUps']['items'][0]['kind'] == 'steer'
            assert steer('keep completed tool results', lease)['draft'] == ''
            reply_tool(event, dict(ok=True, text='first tool completed'))
        elif mode == 'partial':
            call('aiAnnotationAdd', text='reference note', annotation=dict(kind='source', sources=[dict(
                 file='main.tex', startLine=1, endLine=1, offset=0, text='frozen excerpt',
                 revision=sha256(source.read_bytes()).hexdigest())]))
            call('aiAttachmentAdd', attachments=[dict(kind='upload', path=str(upload))])
            assert steer('use the second method', lease)['draft'] == ''
            source.write_text('edited afterwards\n')
        else:
            assert steer('remain unknown if connection drops', lease)['draft'] == ''

        final = None
        while final is None:
            event = next_event()
            assert event['event'] != 'projectTool', event
            if event['event'] == 'result':
                assert event['ok'], event
                final = active(event['result'])
        assert process.wait(timeout=10) == 0
        assert len(seen) == (3 if mode == 'project' else 2) and len(final['turns']) == 1, (len(seen), final)
        if mode == 'project':
            assert content(seen[-1]['input'], '最后一次修改之后尚未尝试 compile_project')
            assert final['turns'][0]['answer'].count('已保留完成的项目工具，按引导结束本轮。') == 1
        accepted = [item for item in recorded if item['event'] == 'steerAccepted']
        stored = json.loads(notebook.read_text())['Conversations'][0]
        if mode == 'unknown':
            assert not accepted and final['turns'][-1]['incomplete']
            item, = final['followUps']['items']
            assert item['kind'] == 'steer' and item['state'] == 'unknown' and final['followUps']['paused']
            assert not active(call('aiQueue', queueAction='resume'))['followUps']['canDispatch']
            assert len(seen) == 2, 'The unconfirmed steering message was replayed'
        else:
            assert not final['turns'][-1]['incomplete'] and final['followUps']['items'] == []
            receipt_ids = [item['Id'] for item in stored['Turns'][-1]['__texeed_steering_history_v1']]
            assert [item['id'] for item in accepted] == receipt_ids and len(set(receipt_ids)) == len(receipt_ids)
            if mode == 'partial':
                assert len(accepted) == 1 and all(content(seen[-1]['input'], value) for value in (
                    'part before steering', 'use the second method', 'live.md', 'frozen excerpt', 'evidence.txt'))
                assert 'part before steering' in final['turns'][-1]['answer']
                assert not any(tool['name'] == 'attachments' for tool in seen[0]['tools'])
                assert any(tool['name'] == 'attachments' for tool in seen[1]['tools'])
            else:
                outputs = {item['call_id']: item['output'] for item in seen[-1]['input'] if item.get('type') == 'function_call_output'}
                assert len(accepted) == 2, accepted
                assert '已创建 completed.tex' in outputs['first-tool'] and '尚未开始执行' in outputs['second-tool']
                assert project_events == ['list', 'create'] and not (root / 'skipped.tex').exists()
                payload = json.dumps(seen[-1]['input'], ensure_ascii=False)
                assert 'live.md' in payload and 'queued.tex' in payload
                assert 0 <= payload.index('stop future tools') < payload.index('keep completed tool results')
        if mode == 'partial':
            call('aiDraft', text='late independent draft')
            rejected = call('aiQueue', expected=False, queueAction='steer', text='late independent draft',
                            turnId=lease['id'], steeringChannel=lease['text'])
            assert '已结束' in rejected and active(call('aiNotebook'))['draft'] == 'late independent draft'
        print(f'PASS steering {mode}, existing turn and exact provider receipts')
    finally:
        release.set()
        if process is not None and process.poll() is None:
            process.kill()
            process.wait(timeout=5)
        server.shutdown()
        worker.join()
        server.server_close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    args = parser.parse_args()
    command = [str(args.bridge.resolve())]
    if args.bridge.suffix == '.dll':
        command.insert(0, os.environ.get('DOTNET', 'dotnet'))
    for variant in ('partial', 'project', 'unknown'):
        verify(command, variant)
