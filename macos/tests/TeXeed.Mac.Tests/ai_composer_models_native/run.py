"""Exercise native AI composer menu tracking and real loopback model requests."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import plistlib
import statistics
import subprocess
import tempfile
from threading import Thread
import time

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def build(source, output, historical=False):
    app = output / 'ComposerModelsProbe.app' / 'Contents'
    binary = app / 'MacOS' / 'ComposerModelsProbe'
    binary.parent.mkdir(parents=True)
    (app / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier='org.texeed.ComposerModelsProbe',
        CFBundleExecutable='ComposerModelsProbe', CFBundlePackageType='APPL')))
    sources = sorted((source / 'src/TeXeed.Mac/Sources/TeXeedMac').glob('*.swift'))
    flags = [] if historical else ['-D', 'TEXEED_MODEL_CANDIDATE']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-O', '-j', '4', *flags,
                    *[str(file) for file in sources if file.name != 'AppDelegate.swift'],
                    str(HERE / 'Probe.swift'), '-o', binary], check=True)
    return binary


def run(binary, bridge, output, measuring=False, historical=False, check_context=False, check_defaults=False):
    directory = Path(tempfile.mkdtemp(prefix='run-', dir=output))
    project = directory / 'project'
    project.mkdir()
    home = directory / 'home'
    notebooks = home / 'ai' / 'projects'
    notebooks.mkdir(parents=True)
    saved = notebooks / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    left = dict(Id='left', Title='会话 A', Draft='左栏未发送草稿 A-23', Permission=0)
    if not check_defaults:
        left.update(SelectedModelId='fixture-alpha', SelectedReasoningEffort='low', ModelPreferenceExplicit=True)
    saved.write_text(json.dumps(dict(ActiveConversationId='left', Conversations=[
        left,
        dict(Id='right', Title='会话 B', Draft='右栏未发送草稿 B-47', SelectedModelId='fixture-beta',
             SelectedReasoningEffort='medium', ModelPreferenceExplicit=True, Permission=0),
    ]), ensure_ascii=False))

    requests = []
    catalog = [
        dict(id='fixture-alpha', display_name='模型 A', supported_reasoning_levels=['low', 'high'], default_reasoning_level='low', context_window=1000),
        dict(id='fixture-beta', display_name='模型 B', supported_reasoning_levels=['medium', 'low'], default_reasoning_level='medium'),
    ]

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path != '/v1/models':
                self.send_error(404)
                return
            if (directory / 'hide-beta').exists():
                available = catalog[:1]
            elif (directory / 'hide-alpha').exists():
                available = catalog[1:]
            else:
                available = catalog
            self.respond(json.dumps(dict(data=available), ensure_ascii=False).encode(), 'application/json')

        def do_POST(self):
            if self.path != '/v1/responses':
                self.send_error(404)
                return
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            index = len(requests)
            requests.append(payload)
            (directory / f'request-{index}').write_text(json.dumps(payload, ensure_ascii=False))
            for _ in range(300):
                if (directory / f'release-{index}').exists():
                    break
                time.sleep(.03)
            result = dict(type='response.completed', response=dict(usage=dict(input_tokens=100, output_tokens=5), output=[
                dict(type='message', role='assistant', content=[dict(type='output_text', text='模型 B 的模拟答复')])
            ]))
            self.respond(('data: ' + json.dumps(result, ensure_ascii=False) + '\n\n').encode(), 'text/event-stream')

        def respond(self, body, content_type):
            self.send_response(200)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    server = ThreadingHTTPServer(('127.0.0.1', 0), Provider)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    profiles = dict(ActiveProfileId='fixture', Profiles=[dict(Id='fixture', Name='两个测试模型',
                    BaseUrl=f'http://127.0.0.1:{server.server_port}/v1', Model='' if check_defaults else 'fixture-alpha', ReasoningEffort='low', Kind='responses')])
    (home / 'ai' / 'mac-profiles.json').write_text(json.dumps(profiles, ensure_ascii=False))
    try:
        print(f'Evidence: {directory}', flush=True)
        args = [binary, project, directory]
        if measuring:
            args.append('--measure')
        if historical:
            args.append('--historical')
        if check_context:
            args.append('--check-context')
        if check_defaults:
            args.append('--check-defaults')
        env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()), CFFIXED_USER_HOME=str(home))
        subprocess.run(args, check=True, env=env, timeout=55)
        if not measuring:
            assert len(requests) == (2 if check_context else 1) and requests[0]['model'] == 'fixture-beta'
            assert 'reasoning' not in requests[0] and 'effort' not in requests[0]
            conversations = {item['Id']:item for item in json.loads(saved.read_text())['Conversations']}
            left, right = conversations['left'], conversations['right']
            assert (left['SelectedModelId'], left['SelectedReasoningEffort'], left['Permission']) == (
                'fixture-alpha', 'low', 1)
            assert (right['SelectedModelId'], right['SelectedReasoningEffort'], right['Draft']) == (
                'fixture-beta', 'medium', '右栏未发送草稿 B-47')
            assert len(left['Turns']) == (2 if check_context else 1) and len(right.get('Turns', [])) == 0
            if check_context:
                assert requests[1]['model'] == 'fixture-alpha' and requests[1]['reasoning']['effort'] == 'low'
                assert left['ContextUsage'] == dict(Model='fixture-alpha', InputTokens=100, OutputTokens=5, ContextWindow=1000)
                assert right.get('ContextUsage') is None
            if check_defaults:
                assert json.loads((home / 'ai' / 'mac-profiles.json').read_text())['Profiles'][0]['Model'] == 'fixture-beta'
        return json.loads((directory / 'metrics.json').read_text())
    finally:
        server.shutdown()
        worker.join()
        server.server_close()


def compare(args):
    composer_catalog = 'src/TeXeed.Mac/Sources/TeXeedMac/AIComposerCatalog.swift'
    baseline_dialog = subprocess.run(["git", "cat-file", '-e', mac_history.source(f'{args.baseline}:{composer_catalog}')],
                                     cwd=ROOT, stderr=subprocess.DEVNULL).returncode != 0
    previous = args.output / 'previous-source'
    if not args.baseline_binary:
        previous.mkdir()
        tar = subprocess.check_output(mac_history.archive(args.baseline, 'src/TeXeed.Mac'), cwd=ROOT)
        subprocess.run(['tar', '-x', '-C', previous], input=tar, check=True)
    with ThreadPoolExecutor(2) as pool:
        candidate = pool.submit(build, ROOT, args.output / 'candidate') if not args.binary else None
        baseline = (pool.submit(build, previous, args.output / 'baseline', baseline_dialog)
                    if not args.baseline_binary else None)
        binaries = dict(candidate=args.binary or candidate.result(), baseline=args.baseline_binary or baseline.result())
    rows = []
    for sample in range(1, args.rounds + 2):
        order = ('candidate', 'baseline') if sample % 2 else ('baseline', 'candidate')
        for version in order:
            old = version == 'baseline'
            result = run(binaries[version], args.baseline_bridge if old else args.bridge, args.output, True, old and baseline_dialog)
            rows.append(dict(version=version, sample=sample, warmup=sample == 1, **result))
    medians = {}
    for version in binaries:
        samples = [row for row in rows if not row['warmup'] and row['version'] == version]
        medians[version] = {key: round(statistics.median(row[key] for row in samples), 2)
                            for key in samples[0] if key not in ('version', 'sample', 'warmup')}
    evidence = dict(baseline=args.baseline, machine=subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip(),
                    macOS=subprocess.check_output(['sw_vers', '-productVersion'], text=True).strip(),
                    swift=subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True).splitlines()[0], medians=medians, samples=rows)
    (args.output / 'performance.json').write_text(json.dumps(evidence, indent=2) + '\n')
    print(json.dumps(medians, indent=2), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    parser.add_argument('--output', type=Path, default=ROOT / 'artifacts/ai-models-native')
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--check-context', action='store_true', help='Assert live and reopened context usage on both models')
    parser.add_argument('--check-defaults', action='store_true', help='Start with an empty default and then remove the active default from the catalog')
    parser.add_argument('--baseline')
    parser.add_argument('--baseline-bridge', type=Path)
    parser.add_argument('--baseline-binary', type=Path, help='Reuse the native probe built against the baseline source')
    parser.add_argument('--rounds', type=int, default=5)
    args = parser.parse_args()
    if bool(args.baseline) != bool(args.baseline_bridge) or args.rounds < 1:
        parser.error('use --baseline and --baseline-bridge together with at least one round')
    args.output.mkdir(parents=True, exist_ok=True)
    if args.baseline:
        compare(args)
    else:
        binary = args.binary or build(ROOT, args.output / 'probe')
        run(binary, args.bridge, args.output, check_context=args.check_context, check_defaults=args.check_defaults)
