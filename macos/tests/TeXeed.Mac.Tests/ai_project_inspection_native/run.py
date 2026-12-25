"""Read-only AppKit/Responses loopback using the original WPF discovery fixture."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
from threading import Thread

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
TEMPLATE = 'template/nested/generic-template.sty'


def call(identity, name, **arguments):
    return dict(type='function_call', id=identity, call_id=identity, name='project.'+name,
                arguments=json.dumps(arguments))


def run(bridge, output, windows=False):
    output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(prefix='run-', dir=output.resolve()))
    print(f'Evidence: {evidence}', flush=True)
    app = evidence / 'AIProjectInspectionProbe.app' / 'Contents'
    executable = app / 'MacOS' / 'AIProjectInspectionProbe'
    executable.parent.mkdir(parents=True)
    (app / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier='org.texeed.AIProjectInspectionProbe', CFBundleExecutable=executable.name, CFBundlePackageType='APPL')))
    sources = ROOT / 'src/TeXeed.Mac/Sources/TeXeedMac'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *map(str, sorted(
        path for path in sources.glob('*.swift') if path.name != 'AppDelegate.swift')), str(HERE / 'Probe.swift'), '-o', executable], check=True)

    root = evidence / 'project'
    root.mkdir()
    files = {
        'main.tex': '\\documentclass{article}\n\\begin{document}Body remains.\\end{document}\n',
        'README.md': f'Use {TEMPLATE}. ReadmeUniqueMarker.',
        'Makefile': 'main.pdf: main.tex\n\txelatex main.tex\n',
        '.latexmkrc': 'BuildMetadataMarker .latexmkrc',
        '.vscode/settings.json': 'BuildMetadataMarker .vscode/settings.json',
        '.vscode/build-note.sh': 'BuildMetadataMarker .vscode/build-note.sh',
        '.vscode/private.tex': 'ExcludedMetadataMarker',
        '.vscode/extensions.json': 'ExcludedMetadataMarker',
        '.texeed/ignored.tex': 'DoNotDiscoverMarker',
        'build/ignored.tex': 'DoNotDiscoverMarker',
        'main.aux': 'DoNotDiscoverMarker',
        **{f'pages/page-{index:03}.md': 'small' for index in range(510)},
    }
    exact = json.loads((HERE/'windows-readonly.json').read_text()) if windows else None
    if exact:
        files = exact['files']
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
    outside = evidence / 'outside'
    outside.mkdir()
    (outside/'settings.json').write_text('PARITY-OUTSIDE-SENTINEL')
    if not exact:
        template = root / TEMPLATE
        template.parent.mkdir(parents=True)
        original = '% 独立协议模板\r\n\\newcommand{\\protocolname}{OriginalProtocol}\r\n'
        template.write_bytes(original.encode('utf-16'))
        assets = root / 'assets'
        assets.mkdir()
        (assets/'image.png').write_bytes(bytes.fromhex('89504e4700'))
        (root/'.vscode/build-link.sh').symlink_to(outside/'settings.json')
        (root/'linked').symlink_to(outside, target_is_directory=True)
    before = {name: ((root/name).read_bytes(), (root/name).stat().st_mtime_ns) for name in files}
    home = evidence / 'home'
    notebooks = home / 'ai' / 'projects'
    notebooks.mkdir(parents=True)
    notebook = notebooks / (sha256(str(root).upper().encode()).hexdigest().upper() + '.json')
    notebook.write_text(json.dumps(dict(ActiveConversationId='read', Conversations=[dict(Id='read', Title='Read-only fixture', Permission=2)])))
    requests = []

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            requests.append(payload)
            if len(requests) == 1 and exact:
                items = [call(case['id'], case['tool'], **case['arguments']) for case in exact['calls']]
            elif len(requests) == 1:
                items = [
                    call('catalog', 'list_files'), call('nested', 'list_directory', path='template', depth=2, offset=0),
                    call('config', 'list_directory', path='.vscode', depth=8, offset=0),
                    call('start', 'list_directory', path='pages', depth=1, offset=0),
                    call('next', 'list_directory', path='pages', depth=1, offset=500),
                    call('original', 'search_source', query='OriginalProtocol'), call('current', 'search_source', query='UnsavedBufferMarker'),
                    call('stale', 'search_source', query='Body remains.'), call('readme', 'search_source', query='ReadmeUniqueMarker'),
                    call('file', 'read_source', file=TEMPLATE, start_line=1, line_count=20),
                    call('escaped', 'list_directory', path='../outside', depth=8, offset=0),
                    call('link', 'list_directory', path='linked', depth=1, offset=0),
                    call('hidden', 'read_source', file='.vscode/private.tex', start_line=1, line_count=20),
                    call('binary', 'read_source', file='assets/image.png', start_line=1, line_count=20),
                    call('write', 'create_source', file='forbidden.tex', content='write'),
                    call('compile', 'compile_project', entry_file=''),
                ]
            else:
                items = [dict(type='message', role='assistant', content=[dict(type='output_text', text='只读已核对')])]
            response = ('data: ' + json.dumps(dict(type='response.completed', response=dict(output=items))) + '\n\n').encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Content-Length', str(len(response)))
            self.end_headers()
            self.wfile.write(response)

    server = ThreadingHTTPServer(('127.0.0.1', 0), Provider)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    (home/'ai/mac-profiles.json').write_text(json.dumps(dict(ActiveProfileId='fixture', Profiles=[dict(
        Id='fixture', Name='Isolated fixture', BaseUrl=f'http://127.0.0.1:{server.server_port}/v1',
        Model='fixture', ReasoningEffort='', Kind='responses')])))
    try:
        env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()), CFFIXED_USER_HOME=str(home))
        markers = [exact['disk'], exact['live'], exact['unloaded']] if exact else ['Body remains.', 'UnsavedBufferMarker.', TEMPLATE]
        subprocess.run([executable, root, *markers], check=True, env=env, timeout=70)
        assert len(requests) == 2, len(requests)
        tools = next(item for item in requests[0]['tools'] if item['name'] == 'project')
        names = {item['name'] for item in tools['tools']}
        assert names == {'list_files', 'list_directory', 'search_source', 'read_source'}, names
        facts = {item['call_id']: item['output'] for item in requests[-1]['input'] if item.get('type') == 'function_call_output'}
        if exact:
            advisory = '文件读取工具不执行脚本；需要命令、Git 历史或其他文件操作时按本轮权限使用 shell。'
            for case in exact['calls']:
                result = facts[case['id']]
                if case['error']:
                    assert result == '操作失败：' + case['error'], (case['id'], result)
                else:
                    expected = case['response'].replace(advisory, '').replace('\\', '/').replace('\r\n', '\n')
                    assert result.strip() == expected.strip(), (case['id'], expected, result)
        else:
            assert all(part in facts['catalog'] for part in ('项目根目录', '主文件：main.tex', '编译引擎', '[未引用源码] '+TEMPLATE,
                                                             'README.md', 'Makefile', 'assets/image.png', '只读构建配置'))
            assert all(part not in facts['catalog'] for part in ('ignored.tex', 'main.aux', 'private.tex', 'build-link.sh', '需要命令', 'OriginalProtocol'))
            assert TEMPLATE in facts['nested'] and TEMPLATE not in facts['config']
            assert 'build-note.sh' in facts['config'] and 'private.tex' not in facts['config'] and 'extensions.json' not in facts['config']
            assert 'offset=500' in facts['start'] and 'page-500.md' not in facts['start']
            assert 'page-500.md' in facts['next'] and 'page-509.md' in facts['next']
            assert TEMPLATE+':2:' in facts['original'] and 'README.md:1:' in facts['readme']
            assert 'main.tex:2:' in facts['current'] and '未找到匹配' in facts['stale']
            assert 'OriginalProtocol' in facts['file'] and 'SHA256=' in facts['file']
            assert '相对源码路径' in facts['escaped'] and '符号链接' in facts['link'] and '普通相对源码路径' in facts['hidden']
            assert '二进制' in facts['binary'] and all('权限' in facts[name] for name in ('write', 'compile'))
            assert not (root/'forbidden.tex').exists() and template.read_bytes() == original.encode('utf-16')
        assert {name: ((root/name).read_bytes(), (root/name).stat().st_mtime_ns) for name in files} == before
        (evidence/'inspection-results.json').write_text(json.dumps(facts, ensure_ascii=False, indent=2) + '\n')
        if exact:
            print('PASS same Windows calls, line order, errors and source file metadata')
        else:
            print('PASS inventory bounds, source decoding, permissions and draft preservation')
    finally:
        server.shutdown()
        thread.join()
        server.server_close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    parser.add_argument('--output', type=Path, default=ROOT / 'artifacts/ai-project-inspection-native')
    parser.add_argument('--windows-fixture', action='store_true', help='Compare exact original WPF discovery calls, output and order')
    options = parser.parse_args()
    run(options.bridge, options.output, options.windows_fixture)
