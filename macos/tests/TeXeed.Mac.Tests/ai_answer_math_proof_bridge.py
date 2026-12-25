"""Verify automatic repair of one actual TeX error and use of the resulting rendering cache."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import tempfile
from threading import Thread


def run(bridge, folder):
    project = folder / 'project'
    project.mkdir()
    home = folder / 'state'
    env = dict(os.environ, TEXEED_HOME=str(home))
    bad = r'\frac{x^2^3}{2}'
    repaired = r'\frac{x^{2^3}}{2}'
    prose = '分数给出这里需要的比值。'
    requests = []

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            requests.append(payload)
            answer = f'{prose}\n\n${bad if len(requests) == 1 else repaired}$'
            output = [dict(type='message', role='assistant', content=[dict(type='output_text', text=answer)])]
            frame = (f'data: {json.dumps(dict(type="response.completed", response=dict(output=output)), ensure_ascii=False)}\n\n').encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Content-Length', str(len(frame)))
            self.end_headers()
            self.wfile.write(frame)

    def call(command, **values):
        request = dict(command=command, root=str(project)) | values
        result = subprocess.run([bridge], input=json.dumps(request, ensure_ascii=False).encode(),
                                env=env, capture_output=True, timeout=45, check=True)
        response = json.loads(result.stdout)
        assert response['ok'], response
        return response['result']

    with ThreadingHTTPServer(('127.0.0.1', 0), Provider) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            call('aiConfigure', aiProfile=dict(id='fixture', name='Local formula', kind='responses', model='fixture',
                 reasoningEffort='', baseUrl=f'http://127.0.0.1:{server.server_port}/v1'), activateProfile=True)
            initial = call('aiNotebook')['activeConversationId']
            result = call('aiSend', conversationId=initial, text='请解释这个比值，并保留完整公式。')
            turn = result['conversations'][0]['turns'][-1]
            assert len(requests) == 2, len(requests)
            repair_payload = requests[1]
            repair_messages = [item['content'] for item in repair_payload['input'] if isinstance(item.get('content'), str)]
            assert any(bad in text and 'Double superscript' in text for text in repair_messages), repair_messages
            assert repair_payload['tools'] == []
            assert '仅校对上一份回答的数学排版' in repair_payload['instructions']
            assert not turn['incomplete'] and turn['answer'] == f'{prose}\n\n${repaired}$', turn['answer']
            notebook = next((home / 'ai' / 'projects').glob('*.json'))
            stored = json.loads(notebook.read_text())['Conversations'][0]['Turns'][-1]
            assert any('公式排版检查通过' in segment['Text'] for segment in stored['Segments'])
            assert any('Double superscript' in segment.get('Details', '') for segment in stored['Segments'])
            files = list((home / 'ai' / 'math-svg').glob('*.svg'))
            assert len(files) == 1 and b'<svg' in files[0].read_bytes(), files
            reopened = call('aiNotebook', conversationId=initial)['conversations'][0]['turns'][-1]
            assert reopened['answer'] == turn['answer']
            print('PASS one real TeX error, no-tools automatic correction, validated final answer, cached SVG and reopen')
        finally:
            server.shutdown()
            worker.join()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='texeed-answer-math-proof-') as folder:
        run(args.bridge.resolve(), Path(folder).resolve())
