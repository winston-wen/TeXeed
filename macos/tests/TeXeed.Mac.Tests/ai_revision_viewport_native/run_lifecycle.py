#!/usr/bin/env python3
"""Run ordinary send and tab navigation in the AppKit workspace with isolated drafts."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile
from threading import Thread
import time

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path('src/TeXeed.Mac/Sources/TeXeedMac')
PROMPT = '请简单确认收到这条普通消息。'
REPLY = '已收到普通消息。'


def build(directory, revision):
    source = directory / SWIFT
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SWIFT)), cwd=ROOT)
        subprocess.run(['tar', '-x', '-C', directory], input=archive, check=True)
    else:
        shutil.copytree(ROOT / SWIFT, source)
    delegate = source / 'AppDelegate.swift'
    code = delegate.read_text().replace('@main struct TeXeedMain', 'struct TeXeedMain', 1)
    for line in ('        NSApp.activate(ignoringOtherApps: true)\n', '        window.makeKeyAndOrderFront(nil)\n',
                 '        window.setFrameAutosaveName("TeXeed Main")\n'):
        code = code.replace(line, '', 1)
    delegate.write_text(code + '''
extension AppDelegate {
    var lifecycleWorkspace: WorkspaceView { workspace }
    func lifecycleOpen(_ id: String) { openAIConversation(id) }
    func lifecycleClose() async {
        let controllers = aiControllers
        closeAllAIConversations()
        for controller in controllers { await controller.finishCleanup() }
    }
}
''')
    exe = directory / 'RevisionLifecycleProbe'
    probe_source = directory / 'LifecycleProbe.swift'
    shutil.copy2(HERE / probe_source.name, probe_source)
    with (directory / 'build.log').open('w') as log:
        result = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-O',
                                 '-whole-module-optimization', *sorted(source.glob('*.swift')),
                                 probe_source, '-o', exe], stdout=log, stderr=log, timeout=220)
    if result.returncode:
        raise RuntimeError((directory / 'build.log').read_text())
    return exe


def run(exe, directory, bridge, observe):
    root = directory / 'project'
    root.mkdir()
    source = root / 'main.tex'
    source.write_text('\\documentclass{article}\n\\begin{document}Isolated revision fixture.\\end{document}\n')
    home = directory / 'home'
    store = home / 'ai/projects'
    store.mkdir(parents=True)
    book_path = store / (sha256(str(root).upper().encode()).hexdigest().upper() + '.json')
    first_text = '原本的第一轮正文。\n\n' + '\n\n'.join(f'滚动夹具的第 {i} 段。' for i in range(1, 16))
    second_text = '原本的第二轮正文。'
    book_path.write_text(json.dumps(dict(ActiveConversationId='drafts', Conversations=[
        dict(Id='drafts', Title='同时整理两轮', Draft=PROMPT, Permission=0, Turns=[
            dict(Id='first', Question='第一轮', Answer=first_text), dict(Id='second', Question='第二轮', Answer=second_text)]),
        dict(Id='neighbor', Title='旁边的会话', Draft='旁边会话的草稿。', Permission=0, Turns=[
            dict(Id='origin', Question='邻近的问题', Answer='邻近会话的正文。')]),
    ]), ensure_ascii=False))
    sent = []

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path != '/v1/models':
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"object":"list","data":[{"id":"fixture","object":"model"}]}')

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            sent.append(payload)
            (directory / 'request.json').write_text(json.dumps(payload, ensure_ascii=False))
            for _ in range(1000):
                if (directory / 'release').exists():
                    break
                time.sleep(0.02)
            else:
                self.send_error(408)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
            response = dict(type='response.completed', response=dict(output=[dict(
                type='message', role='assistant', content=[dict(type='output_text', text=REPLY)])]))
            self.wfile.write(('data: ' + json.dumps(response, ensure_ascii=False) + '\n\n').encode())

    server = ThreadingHTTPServer(('127.0.0.1', 0), Responses)
    Thread(target=server.serve_forever, daemon=True).start()
    (home / 'ai/mac-profiles.json').write_text(json.dumps(dict(ActiveProfileId='local', Profiles=[dict(
        Id='local', Name='回环夹具', Kind='responses', Model='fixture', ReasoningEffort='',
        BaseUrl=f'http://127.0.0.1:{server.server_port}/v1')])))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()))
    args = [exe, '--probe', source, directory] + (['--observe'] if observe else [])
    try:
        with (directory / 'appkit.log').open('w') as log:
            result = subprocess.run(args, env=env, stdout=log, stderr=log, timeout=55)
    finally:
        server.shutdown()
        server.server_close()
    if result.returncode:
        raise RuntimeError(f'Probe exit code {result.returncode}\n' + (directory / 'appkit.log').read_text())
    assert len(sent) == 1 and PROMPT in json.dumps(sent[0], ensure_ascii=False), sent
    book = json.loads(book_path.read_text())
    main, other = book['Conversations']
    assert main['Draft'] == '' and other['Draft'] == '旁边会话的草稿。'
    first, second, added = main['Turns']
    assert first['Answer'] == first_text and second['Answer'] == second_text
    assert not first.get('RevisionHistory') and not second.get('RevisionHistory')
    assert first['UserRevisionDraft']['Rows'][0]['Text'] == '第一轮未完成的整理。'
    assert second['UserRevisionDraft']['Rows'][0]['Text'] == '第二轮未完成的整理。'
    assert added['Prompt'] == PROMPT and added['Answer'] == REPLY
    return json.loads((directory / 'native.json').read_text())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bridge', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--snapshot')
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--observe', action='store_true')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix='revision-lifecycle-', dir=args.output.resolve()))
    print(f'Evidence: {run_dir}', flush=True)
    probe = args.binary or build(run_dir, args.snapshot)
    print(json.dumps(run(probe, run_dir, args.bridge, args.observe), ensure_ascii=False))
