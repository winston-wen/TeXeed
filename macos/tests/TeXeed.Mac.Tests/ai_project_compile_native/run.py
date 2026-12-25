"""Exercise the AppKit project tool with local Responses SSE and real TeX Live."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from threading import Thread

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def tex(body, shared=''):
    return r'\documentclass{article}' + '\n' + shared + r'\begin{document}' + '\n' + body + '\n' + r'\end{document}' + '\n'


def call(name, entry):
    return dict(type='function_call', id=name, call_id=name, name='project.compile_project',
                arguments=json.dumps(dict(entry_file=entry)))


def finish():
    return dict(type='message', role='assistant', content=[dict(type='output_text', text='Fixture verified')])


def run(bridge, binary, output, research_note=False):
    source = ROOT / 'src/TeXeed.Mac/Sources/TeXeedMac'
    output.mkdir(parents=True, exist_ok=True)
    evidence = Path(tempfile.mkdtemp(prefix='run-', dir=output.resolve()))
    print(f'Evidence: {evidence}', flush=True)
    bundle = evidence / 'CompileProbe.app' / 'Contents'
    executable = bundle / 'MacOS' / 'CompileProbe'
    executable.parent.mkdir(parents=True)
    (bundle / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier='org.texeed.AICompileProbe', CFBundleExecutable='CompileProbe', CFBundlePackageType='APPL')))
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *map(str, sorted(
        path for path in source.glob('*.swift') if path.name != 'AppDelegate.swift')), str(HERE / 'Probe.swift'), '-o', executable], check=True)

    root = evidence / 'project'
    if research_note:
        scenario = json.loads((HERE / 'research-note.json').read_text())
        shutil.copytree(ROOT.parent / 'examples/ResearchNote', root, symlinks=True, ignore=shutil.ignore_patterns('.texeed'))
        for name, content in scenario['sources'].items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding='utf-8')
    else:
        scenario = dict(alternate='notes/alternate.tex', broken='notes/broken.tex',
                        defaultBefore='Default marker', defaultAfter='Saved default marker',
                        alternateAfter='Alternate marker', defaultPages=1, alternatePages=1, alternateSyncLine=4)
        notes = root / 'notes'
        notes.mkdir(parents=True)
        (root / 'main.tex').write_text(tex('Default marker'), encoding='utf-8')
        (root / 'shared.tex').write_text(r'\newcommand{\FixtureMarker}{Alternate marker}', encoding='utf-8')
        (root / scenario['alternate']).write_text(tex(r'\FixtureMarker', r'\input{shared.tex}' + '\n'), encoding='utf-8')
        (root / scenario['broken']).write_text(tex(r'\UnrecognizedNativeFixture'), encoding='utf-8')
    expectations = evidence / 'compile-expectations.json'
    expectations.write_text(json.dumps(scenario))
    outside = evidence / 'outside.tex'
    outside.write_text(scenario.get('outside', tex('Outside marker')), encoding='utf-8')
    outside_bytes = outside.read_bytes()
    (root / 'linked.tex').symlink_to(outside)
    home = evidence / 'home'
    notebooks = home / 'ai' / 'projects'
    notebooks.mkdir(parents=True)
    notebook = notebooks / (sha256(str(root).upper().encode()).hexdigest().upper() + '.json')
    notebook.write_text(json.dumps(dict(
        ActiveConversationId='compiled', Conversations=[dict(Id='compiled', Title='Compile fixture', Permission=0)])))
    requests = []
    results = {}

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            requests.append(payload)
            project = next(item for item in payload['tools'] if item.get('name') == 'project')
            assert 'compile_project' in [item['name'] for item in project['tools']]
            results.update({item['call_id']: item['output'] for item in payload['input']
                            if item.get('type') == 'function_call_output'})
            if len(requests) == 1:
                items = [call('default', '')]
            elif len(requests) == 2:
                items = [call('alternate', scenario['alternate']), call('broken', scenario['broken']),
                         call('escape', '../outside.tex'), call('link', 'linked.tex'), call('missing', 'missing.tex')]
            else:
                items = [finish()]
            response = ('data: ' + json.dumps(dict(type='response.completed', response=dict(output=items))) + '\n\n').encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Content-Length', str(len(response)))
            self.end_headers()
            self.wfile.write(response)

    server = ThreadingHTTPServer(('127.0.0.1', 0), Provider)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    (home / 'ai' / 'mac-profiles.json').write_text(json.dumps(dict(ActiveProfileId='fixture', Profiles=[dict(
        Id='fixture', Name='Native compiler fixture', BaseUrl=f'http://127.0.0.1:{server.server_port}/v1',
        Model='fixture', ReasoningEffort='', Kind='responses')])))
    try:
        env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()), CFFIXED_USER_HOME=str(home))
        subprocess.run([executable, root, binary, expectations], check=True, env=env, timeout=65)
        assert len(requests) == 3, len(requests)
        for key, target in [('default', 'main.tex'), ('alternate', scenario['alternate'])]:
            assert '编译成功' in results[key] and f'入口：{target}' in results[key] and '引擎：xelatex' in results[key], results[key]
        assert '当前默认入口仍为 main.tex' in results['alternate'], results['alternate']
        assert '编译失败' in results['broken'] and f"错误 {scenario['broken']}:3 Undefined control sequence." in results['broken'], results['broken']
        assert '相对源码路径' in results['escape'], results['escape']
        assert '符号链接' in results['link'], results['link']
        assert '找不到指定的编译入口' in results['missing'], results['missing']
        assert outside.read_bytes() == outside_bytes and not (evidence / '.texeed').exists()
        hashes = {name: sha256((root / name).read_bytes()).hexdigest() for name in scenario.get('hashes', {})}
        assert hashes == scenario.get('hashes', {}), hashes
        manifest = {str(pdf.relative_to(root)): sha256(pdf.read_bytes()).hexdigest()
                    for pdf in root.glob('.texeed/preview/**/*.pdf')}
        assert len(manifest) == 2 and {Path(path).stem for path in manifest} == {'main', Path(scenario['alternate']).stem}, manifest
        (evidence / 'compile-results.json').write_text(json.dumps(dict(results=results, pdfs=manifest, sources=hashes), ensure_ascii=False, indent=2) + '\n')
        print('PASS real TeX Live, scoped entry diagnostics, output hashes and preserved default')
    finally:
        server.shutdown()
        worker.join()
        server.server_close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    parser.add_argument('--xelatex', default=shutil.which('xelatex'))
    parser.add_argument('--research-note', action='store_true', help='Replay the ResearchNote files and drafts from the Windows native case')
    parser.add_argument('--output', type=Path, default=ROOT / 'artifacts/ai-project-compile-native')
    args = parser.parse_args()
    if not args.xelatex:
        parser.error('Set --xelatex to the installed TeX Live executable')
    run(args.bridge, args.xelatex, args.output, args.research_note)
