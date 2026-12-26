"""Exercise the shared Windows queue data and durable Mac handoff with a local Responses fixture."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
import subprocess
import tempfile
from threading import Event, Thread

from loopback_server import LoopbackServer


QUEUE = '__texeed_followups_v1'
DISPATCH = '__texeed_queued_message_v1'


def verify(directory, bridge):
    project = directory / 'project'
    project.mkdir()
    upload = project / 'queue-upload.txt'
    upload.write_text('upload-initial-bytes')
    source = project / 'main.tex'
    source.write_text('original source excerpt\n')
    home = directory / 'state'
    storage = home / 'ai' / 'projects'
    storage.mkdir(parents=True)
    notebook = storage / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    notebook.write_text(json.dumps(dict(ActiveConversationId='one', Conversations=[
        dict(Id='one', Title='Primary', Draft='', unknownNotebookField={'kept': True}),
        dict(Id='two', Title='Secondary', Draft='separate conversation'),
    ])))
    env = dict(os.environ, TEXEED_HOME=str(home))
    seen = []
    releases = [Event(), Event()]
    arrived = [Event(), Event()]

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            message = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            index = len(seen)
            seen.append(message)
            if index < len(releases):
                arrived[index].set()
                if not releases[index].wait(timeout=15):
                    self.send_error(400, 'test did not release the request')
                    return
            if 'reject-current' in json.dumps(message['input'][-1]):
                self.send_error(400, 'fixture interruption')
                return
            output = [dict(type='message', role='assistant', content=[dict(type='output_text', text='fixture reply')])]
            wire = ('data: ' + json.dumps(dict(type='response.completed', response=dict(output=output))) + '\n\n').encode()
            try:
                self.send_response(200)
                self.send_header('Content-Type', 'text/event-stream')
                self.send_header('Content-Length', str(len(wire)))
                self.end_headers()
                self.wfile.write(wire)
            except (BrokenPipeError, ConnectionResetError):
                pass

    server = LoopbackServer(Responses)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()

    def payload(command, **kwargs):
        return json.dumps(dict(command=command, root=str(project), conversationId='one',
                               preserveActiveConversation=True) | kwargs)

    def call(command, allowed=True, **kwargs):
        result = subprocess.run(bridge, input=payload(command, **kwargs), text=True, capture_output=True, env=env, timeout=20)
        result.check_returncode()
        reply = json.loads(result.stdout.splitlines()[-1])
        assert reply['ok'] == allowed, (command, reply)
        return reply.get('result') if allowed else reply.get('error')

    processes = []

    def start(command, **kwargs):
        process = subprocess.Popen(bridge, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        processes.append(process)
        process.stdin.write(payload(command, stream=True, **kwargs))
        process.stdin.close()
        return process

    def finish(process):
        result = json.loads(process.stdout.read().splitlines()[-1])
        assert process.wait(timeout=18) == 0 and result['ok'], (result, process.stderr.read())
        return current(result['result'])

    def current(result):
        return next(item for item in result['conversations'] if item['id'] == 'one')

    def update(action, **kwargs):
        return current(call('aiQueue', queueAction=action, **kwargs))

    def enqueue(text):
        call('aiDraft', text=text)
        conversation = update('enqueue', text=text, activeSource='notes/' + text + '.md')
        assert conversation['draft'] == ''
        return conversation['followUps']['items'][-1]['id']

    def ids(conversation):
        return [item['id'] for item in conversation['followUps']['items']]

    try:
        call('aiConfigure', aiProfile=dict(id='mock', name='Local mock', kind='responses', model='fixture',
             baseUrl=f'http://127.0.0.1:{server.server_port}/v1'), activateProfile=True)
        first = start('aiSend', text='active first question', activeSource='main.tex')
        assert arrived[0].wait(12), first.stderr.read() if first.poll() is not None else 'First request did not arrive'
        call('aiAnnotationAdd', text='frozen queue reference', annotation=dict(kind='source', sources=[dict(
            file='main.tex', startLine=1, endLine=1, offset=0, text='original source excerpt',
            revision=sha256(source.read_bytes()).hexdigest())]))
        call('aiAttachmentAdd', attachments=[dict(kind='upload', path=str(upload))])
        queue_a = enqueue('queued one')
        for prompt in ('', ' \t ', '  abc  \n尾行  ', 'queued one'):
            updated = update('edit', queueItemId=queue_a, text=prompt)['followUps']['items'][0]
            assert updated['prompt'] == prompt and updated['entryCount'] == 2
        queue_b = enqueue('queued two')
        assert ids(update('move', queueItemId=queue_b, queueMove=-1)) == [queue_b, queue_a]
        assert update('edit', queueItemId=queue_b, text='queued two edited')['followUps']['items'][0]['prompt'] == 'queued two edited'
        removed = enqueue('removed before dispatch')
        assert ids(update('remove', queueItemId=removed)) == [queue_b, queue_a]
        upload.write_text('disk edited after enqueue')
        source.write_text('changed source excerpt\n')
        large = 'x' * 80_001
        call('aiDraft', text=large)
        assert '8 万字符' in call('aiQueue', allowed=False, queueAction='enqueue', text=large)
        assert update('list')['draft'] == large and ids(update('list')) == [queue_b, queue_a]
        call('aiDraft', text='new draft stays while queue sends')
        assert '草稿已改变' in call('aiQueue', allowed=False, queueAction='enqueue', text='stale draft')
        assert not update('recover')['followUps']['paused'], 'Open/refresh during a live send must not pause the queue'
        assert update('list')['draft'] == 'new draft stays while queue sends'
        releases[0].set()
        assert [turn['prompt'] for turn in finish(first)['turns']] == ['active first question']

        in_flight = start('aiDispatchQueued', queueItemId=queue_b)
        assert arrived[1].wait(12), in_flight.stderr.read() if in_flight.poll() is not None else 'Queued request did not arrive'
        visible = current(call('aiNotebook'))
        turn = visible['turns'][-1]
        assert turn['prompt'] == 'queued two edited' and turn['incomplete'] and ids(visible) == [queue_a]
        assert not update('recover')['followUps']['paused'], 'Recovery touched an active queued send'
        stored = json.loads(notebook.read_text())['Conversations'][0]
        assert stored['Turns'][-1][DISPATCH] == queue_b and stored['Turns'][-1]['Id'] == turn['id']
        assert [item['Id'] for item in stored[QUEUE]['Items']] == [queue_a]
        assert stored['Draft'] == 'new draft stays while queue sends'
        assert stored['unknownNotebookField']['kept']

        in_flight.kill()
        in_flight.wait(timeout=10)
        releases[1].set()
        recovered = update('recover')
        assert recovered['followUps']['paused'] and ids(recovered) == [queue_a]
        assert recovered['turns'][-1]['id'] == turn['id'] and recovered['turns'][-1]['canRetry']
        assert len(current(call('aiDispatchQueued', queueItemId=queue_a))['turns']) == 2 and len(seen) == 2
        retry = current(call('aiSend', turnId=turn['id'], activeSource='different.tex'))
        assert len(retry['turns']) == 3 and retry['turns'][-1]['id'] != turn['id'] and not retry['turns'][-1]['incomplete']
        assert retry['turns'][-2]['id'] == turn['id'] and retry['turns'][-2]['incomplete']
        assert retry['draft'] == 'new draft stays while queue sends' and retry['followUps']['paused']
        assert update('resume')['followUps']['canDispatch']
        finished = current(call('aiDispatchQueued', queueItemId=queue_a))
        assert ids(finished) == [] and finished['draft'] == 'new draft stays while queue sends'
        assert [turn['prompt'] for turn in finished['turns']] == ['active first question', 'queued two edited', 'queued two edited', 'queued one']
        for request, path in zip(seen, ['main.tex', 'notes/queued two.md', 'notes/queued two.md', 'notes/queued one.md'], strict=True):
            sent_input = json.dumps(request['input'][-1], ensure_ascii=False)
            assert path in sent_input and 'different.tex' not in sent_input, sent_input
        assert set(finished['turns'][-1]['attachmentNames']) == {'queue-upload.txt'}
        assert any(ref['text'] == 'frozen queue reference' and ref['sources'][0]['text'] == 'original source excerpt'
                   for ref in finished['turns'][-1]['references'])
        assert 'disk edited after enqueue' not in json.dumps(seen[-1])
        saved = json.loads(notebook.read_text())
        assert saved['Conversations'][1]['Draft'] == 'separate conversation' and QUEUE not in saved['Conversations'][1]

        call('aiDraft', text='')
        call('aiAttachmentAdd', attachments=[dict(kind='upload', path=str(upload))])
        assert '选择要发送的标注' in call('aiSend', allowed=False, text='')
        assert '选择要发送的标注' in call('aiQueue', allowed=False, queueAction='enqueue', text='')
        for queued in (False, True):
            call('aiAnnotationAdd', text='', annotation=dict(kind='source', sources=[dict(
                file='main.tex', startLine=1, endLine=1, offset=0, text='changed source excerpt',
                revision=sha256(source.read_bytes()).hexdigest())]))
            if queued:
                ident = enqueue('')
                call('aiDraft', text='later draft')
                sent = current(call('aiDispatchQueued', queueItemId=ident))
                assert sent['draft'] == 'later draft' and ids(sent) == []
            else:
                sent = current(call('aiSend', text=''))
                assert sent['turns'][-1]['attachmentNames'] == ['queue-upload.txt']
            last = sent['turns'][-1]
            refs = [ref for ref in last['references'] if ref['sources']]
            assert not last['prompt'] and len(refs) == 1 and refs[0]['text'] == ''
            assert refs[0]['sources'][0]['text'] == 'changed source excerpt'
            request = json.dumps(seen[-1]['input'][-1], ensure_ascii=False)
            assert 'changed source excerpt' in request and '请结合统一问题分析此处' not in request, request
            assert not sent['references']

        kept = enqueue('next after interrupted response')
        failed_turn = current(call('aiSend', text='reject-current'))['turns'][-1]
        assert failed_turn['incomplete'] and update('list')['followUps']['paused']
        assert ids(update('list')) == [kept]

        raw = json.loads(notebook.read_text())
        queue = raw['Conversations'][0][QUEUE]
        queue['Items'].insert(0, dict(Id='legacy', Kind='queue', Prompt='uncertain old dispatch', Entries=[],
                                     State='dispatching', DispatchTurnId='missing'))
        queue['Items'].insert(1, dict(Id='delivered', Kind='queue', Prompt='old record already landed', Entries=[],
                                     State='dispatching', DispatchTurnId=finished['turns'][-1]['id']))
        queue['futureData'] = ['keep']
        notebook.write_text(json.dumps(raw))
        legacy = update('recover')
        assert [(item['id'], item['state']) for item in legacy['followUps']['items']] == [('legacy', 'unknown'), (kept, 'pending')]
        assert not update('resume')['followUps']['canDispatch']
        call_count = len(seen)
        assert ids(current(call('aiDispatchQueued', queueItemId='legacy'))) == ['legacy', kept]
        assert len(seen) == call_count and update('retry', queueItemId='legacy')['followUps']['canDispatch']
        assert json.loads(notebook.read_text())['Conversations'][0][QUEUE]['futureData'] == ['keep']
        print('PASS durable queue order, edit and removal, selected snapshots and separate drafts, live handoff, process loss, explicit recovery/retry, bounded next dispatch and legacy states')
    finally:
        for item in releases:
            item.set()
        for process in processes:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=10)
        server.shutdown()
        worker.join()
        server.server_close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    executable = parser.parse_args().bridge.resolve()
    command = [str(executable)]
    if executable.suffix == '.dll':
        command.insert(0, os.environ.get('DOTNET', 'dotnet'))
    with tempfile.TemporaryDirectory(prefix='texeed-ai-queue-') as folder:
        verify(Path(folder).resolve(), command)
