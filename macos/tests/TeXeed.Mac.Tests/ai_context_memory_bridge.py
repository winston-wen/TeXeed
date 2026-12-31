"""Check the actual request mix when a Mac conversation reuses or invalidates its saved summary."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile
from threading import Thread

from loopback_server import LoopbackServer


def verify(bridge, folder):
    project = folder / 'project'
    project.mkdir()
    home = folder / 'state'
    notebooks = home / 'ai' / 'projects'
    notebooks.mkdir(parents=True)
    notebook = notebooks / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    old_marker = '旧答待压缩定位词'
    revised_marker = '修改后的旧答定位词'
    recent_marker = '最近回答完整保留'
    inherited_marker = '上游内容快照'
    history = [
        dict(Id='old', Question='早期问题', Answer=old_marker + '之前的实验与数字。' * 1800),
        dict(Id='recent-1', Question='继续这个实验', Answer='记录第一次观察。'),
        dict(Id='recent-2', Question='看看误差', Answer=recent_marker),
    ]
    for item in history:
        item["Segments"] = [
            dict(Id=event, Kind="activity", Text="local failure", Details="private-transport-marker")
            for event in ("failure", "attempt-7-failure")
        ] + [dict(Id="manual", Kind="activity", Text="review", Details="decision-" + item["Id"])]
    notebook.write_text(json.dumps(dict(ActiveConversationId='main', Conversations=[
        dict(Id='main', Title='长会话', Turns=history, Permission=2),
        dict(Id='branch', Title='追问', ParentConversationId='main', Permission=2,
             InheritedTurns=[dict(Id='ancestor', Question='来源', Answer=inherited_marker)]),
    ]), ensure_ascii=False))
    env = dict(os.environ, TEXEED_HOME=str(home))
    requests = []
    summaries = []

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            if payload['instructions'].startswith('你是会话状态整理器'):
                summaries.append(payload)
                part = re.search(r'第 (\d+)/(\d+) 段', payload['input'][0]['content'])
                text = '早期摘要' + part[1]
            else:
                requests.append(payload)
                text = '本地回环对当前问题的答复'
            output = [dict(type='message', role='assistant', content=[dict(type='output_text', text=text)])]
            frame = (f'data: {json.dumps(dict(type="response.completed", response=dict(output=output)), ensure_ascii=False)}\n\n').encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Content-Length', str(len(frame)))
            self.end_headers()
            self.wfile.write(frame)

    events = []

    def call(command, **values):
        request = dict(command=command, root=str(project), preserveActiveConversation=True) | values
        result = subprocess.run([bridge], input=json.dumps(request, ensure_ascii=False).encode(), env=env,
                                capture_output=True, timeout=25, check=True)
        events[:] = [json.loads(line) for line in result.stdout.splitlines()]
        response = events.pop()
        assert response['ok'], response
        return response['result']

    def input_text(payload):
        return json.dumps(payload['input'], ensure_ascii=False)

    def send(conversation, prompt):
        reply = call('aiSend', stream=True, conversationId=conversation, text=prompt, modelContextWindows={'fixture': 4200})
        turn = next(item for item in reply['conversations'] if item['id'] == conversation)['turns'][-1]
        assert turn['answer'] == '本地回环对当前问题的答复' and not turn['incomplete']

    def main_record(book):
        return next(item for item in book['Conversations'] if item['Id'] == 'main')

    with LoopbackServer(Provider) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            call('aiConfigure', aiProfile=dict(id='fixture', name='Local context', kind='responses', model='fixture',
                 reasoningEffort='', baseUrl=f'http://127.0.0.1:{server.server_port}/v1'), activateProfile=True)
            send('main', '新问题一：请继续')
            book = json.loads(notebook.read_text())
            memory = main_record(book)['ContextMemory']
            assert memory['TurnIds'] == ['old'] and len(memory['Fingerprint']) == 64
            count = len(summaries)
            assert count > 1
            assert memory['Summary'] == '\n\n'.join(f'早期摘要{i+1}' for i in range(count))
            progress = [e['text'] for e in events if e['event'] == 'status' and '正在压缩较早会话' in e['text']]
            # Concurrent requests can report a retry on the same completed count.
            counts = [re.match(r'正在压缩较早会话（已完成 (\d+)/(\d+)）', text).groups() for text in progress]
            expected = [(str(i), str(count)) for i in range(count)]
            assert [item for i, item in enumerate(counts) if not i or item != counts[i-1]] == expected, progress
            assert '正在压缩较早会话' not in json.dumps(main_record(book), ensure_ascii=False)
            assert any(e.get('text', '').startswith('已压缩 1 轮历史') for e in events)
            assert main_record(book)['Turns'][0]['Answer'] == history[0]['Answer']
            assert any(old_marker in input_text(s) for s in summaries) and old_marker not in input_text(requests[0])
            assert recent_marker in input_text(requests[0]) and '新问题一：请继续' in input_text(requests[0])
            assert "private-transport-marker" in notebook.read_text()
            assert "private-transport-marker" not in json.dumps(summaries + requests)
            assert any("decision-old" in input_text(item) for item in summaries)
            assert "decision-recent-2" in input_text(requests[0])
            prior_summaries = len(summaries)

            send('main', '新问题二：继续使用现有约束')
            assert len(summaries) == prior_summaries, 'The second bridge process summarized the same history again'
            assert json.dumps(memory['Summary'], ensure_ascii=False)[1:-1] in input_text(requests[-1]) and recent_marker in input_text(requests[-1])
            assert old_marker not in input_text(requests[-1]) and '新问题二：继续使用现有约束' in input_text(requests[-1])

            book = json.loads(notebook.read_text())
            old_turn = main_record(book)['Turns'][0]
            old_turn['Answer'] = old_turn['Answer'].replace(old_marker, revised_marker)
            notebook.write_text(json.dumps(book, ensure_ascii=False))
            send('main', '按当前的旧答继续')
            fresh = main_record(json.loads(notebook.read_text()))['ContextMemory']
            assert len(summaries) > prior_summaries and any(revised_marker in input_text(s) for s in summaries[prior_summaries:])
            assert fresh['Fingerprint'] != memory['Fingerprint']
            assert '按当前的旧答继续' in input_text(requests[-1])

            send('branch', '这里是什么意思')
            branch_request = requests[-1]
            assert inherited_marker in input_text(branch_request) and '这里是什么意思' in input_text(branch_request)
            assert '不要假定用户已经阅读选文之后的内容' in branch_request['instructions']
            assert '不要假定用户已经阅读选文之后的内容' not in requests[0]['instructions']
            print(f'PASS durable context reuse across four bridge processes, stale fingerprint invalidation and branch guidance ({len(summaries)} summary chunks)')
        finally:
            server.shutdown()
            worker.join()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    with tempfile.TemporaryDirectory(prefix='texeed-context-memory-') as folder:
        verify(parser.parse_args().bridge.resolve(), Path(folder).resolve())
