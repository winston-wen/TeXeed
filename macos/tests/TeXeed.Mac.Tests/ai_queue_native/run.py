"""Compare the AppKit queue with the Windows mock's send, stop and resume sequence."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
import sys
import plistlib
import shutil
import statistics
import subprocess
import tempfile
from threading import Lock, Thread
import time

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history
from loopback_server import LoopbackServer
from native_ci import compile_flags


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def build(source_root, directory, optimize=False):
    app = directory / 'AIQueueProbe.app' / 'Contents'
    executable = app / 'MacOS' / 'AIQueueProbe'
    executable.parent.mkdir(parents=True)
    (app / 'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='org.texeed.AIQueueProbe', CFBundleExecutable='AIQueueProbe', CFBundlePackageType='APPL')))
    sources = source_root / 'src/TeXeed.Mac/Sources/TeXeedMac'
    probe = directory / 'Probe.swift'
    probe.write_bytes((HERE / 'Probe.swift').read_bytes())
    files = sorted(file for file in sources.glob('*.swift') if file.name != 'AppDelegate.swift') + [probe]
    flags = ['-O', '-j', '4'] if optimize else (compile_flags(files, directory) or ['-j', '8'])
    if source_root == ROOT and not optimize:
        flags += ["-DTAB_ACTIVITY"]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *flags,
                    *files, '-o', executable], check=True)
    fonts = app / 'Resources' / 'Assets' / 'Fonts'
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / 'src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf', fonts)
    return executable


def run(bridge, output, executable=None, measuring=False, expected_requests=3, steering=False, verify_steering_notice=True,
        record_handoff=False, annotation_only=False):
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix='run-', dir=output.resolve()))
    project = run / 'project'
    project.mkdir()
    home = run / 'home'
    store = home / 'ai' / 'projects'
    store.mkdir(parents=True)
    notebook = store / (sha256(str(project).upper().encode()).hexdigest().upper() + '.json')
    legacy = dict(Version=1, Paused=False, Items=[
        dict(Id='older', Kind='queue', Prompt='older question', State='dispatching', DispatchTurnId='missing', Entries=[]),
        dict(Id='later', Kind='queue', Prompt='waiting behind older question', State='pending', Entries=[]),
    ])
    marks = ['卷首正文保持不动。'] + [f'队列定位：第 {index} 段。' for index in range(1, 72)]
    answer = '\n\n'.join(marks)
    stamp = '2026-12-07T05:00:00Z'
    long_turn = dict(Id='reference-history', Question='长会话定位夹具', Answer=answer, CreatedAt=stamp, SentAt=stamp,
                     AnsweredAt=stamp, Segments=[dict(Id='history-answer', Kind='final', Text=answer, CreatedAt=stamp)])
    entries = []
    if annotation_only:
        source = project / 'main.tex'
        source.write_text('selected source only')
        entries.append(dict(Id='selection', Title='main.tex', Selected=True, Question='', Sources=[dict(
            File=source.name, StartLine=1, EndLine=1, Offset=0, Text=source.read_text(), Revision=sha256(source.read_bytes()).hexdigest())]))
    waiting = dict(Id='wait', Question='方向', Prompt='方向', Answer='确认方向\n\n{{text:pending}}', EndReason='input',
                   PendingInputSegmentIds=['ask'], texeedFormProtocolVersion=1, CreatedAt=stamp, SentAt=stamp,
                   Segments=[dict(Id='ask', Kind='final', Text='确认方向\n\n{{text:pending}}', CreatedAt=stamp)])
    notebook.write_text(json.dumps(dict(ActiveConversationId='one', Conversations=[
        dict(Id='one', Title='Queue fixture', Turns=[long_turn], Entries=entries),
        dict(Id='two', Title='Legacy fixture', Draft='second conversation draft', __texeed_followups_v1=legacy),
        *([] if measuring else [dict(Id='three', Title='等待', Turns=[waiting])]),
    ])))
    local_fonts = Path.home() / 'Library/Application Support/TeXeed/Fonts/WindowsUI'
    if local_fonts.is_dir():
        target = home / 'Library/Application Support/TeXeed/Fonts/WindowsUI'
        target.mkdir(parents=True)
        for face in ('segoeui.ttf', 'msyh.ttc'):
            if (local_fonts / face).is_file():
                shutil.copy2(local_fonts / face, target)
    print(f'Evidence: {run}', flush=True)
    executable = executable or build(ROOT, run)

    sent = []
    gate = Lock()

    class Response(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            with gate:
                index = len(sent)
                sent.append(payload)
            (run / f'request-{index}').write_text(json.dumps(payload, ensure_ascii=False))
            def event(value):
                return ('data: ' + json.dumps(value) + '\n\n').encode()

            def released(target):
                for _ in range(750):
                    if (run / f'release-{target}').exists():
                        return True
                    time.sleep(0.02)
                return False

            def headers():
                self.send_response(200)
                self.send_header('Content-Type', 'text/event-stream')
                self.end_headers()

            def complete(answer):
                messages = [dict(type='message', role='assistant', content=[dict(type='output_text', text=answer)])]
                self.wfile.write(event(dict(type='response.completed', response=dict(output=messages))))

            try:
                if steering and index % 2 == 0:
                    headers()
                    self.wfile.write(event(dict(type='response.output_text.delta', delta=f'partial {index // 2}')))
                    self.wfile.flush()
                    released(index + 1)
                    return
                if not released(index):
                    self.send_error(400, 'No release from the native probe')
                    return
                headers()
                complete(f'done {index // 2}' if steering else f'mock: {index}')
            except (BrokenPipeError, ConnectionResetError):
                pass

    server = LoopbackServer(Response)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    (home / 'ai' / 'mac-profiles.json').write_text(json.dumps(dict(ActiveProfileId='proof', Profiles=[dict(
        Id='proof', Name='Isolated mock', BaseUrl=f'http://127.0.0.1:{server.server_port}/v1', Model='fixture', ReasoningEffort='', Kind='responses')])))
    try:
        env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge.resolve()), CFFIXED_USER_HOME=str(home))
        args = [executable, project, run] + (['--measurement'] if measuring else ['--steering'] if steering else [])
        if annotation_only:
            args.append('--annotation-only')
        if steering and verify_steering_notice:
            args.append('--expect-handoff-notice')
        if record_handoff:
            args.append('--record-handoff')
        subprocess.run(args, check=True, env=env, timeout=55)
        assert len(sent) == expected_requests, f'Expected {expected_requests} actual loopback requests, saw {len(sent)}'
        conversation = json.loads(notebook.read_text())['Conversations'][0]
        assert conversation['Turns'][0]['Id'] == 'reference-history'
        turns = conversation['Turns'][1:]
        if annotation_only:
            assert len(turns) == 1 and not turns[0]['Prompt'] and not conversation.get('Entries')
            snapshot, = turns[0]['SentAnnotations']
            assert snapshot['Id'] == 'selection' and not snapshot['Question']
            message = json.dumps(sent[0]['input'][-1], ensure_ascii=False)
            assert message.count('selected source only') == 1 and '请结合统一问题分析此处' not in message
            return json.loads((run / 'metrics.json').read_text())
        if steering:
            assert conversation['Draft'] == 'unsubmitted draft'
            assert [turn['Prompt'] for turn in turns] == ['request 0', 'request 1']
            for index, turn in enumerate(turns):
                instruction = ['direct steering', 'converted steering'][index]
                resumes = sent[2 * index + 1]['input']
                assert any(f'partial {index}' in json.dumps(item) for item in resumes), resumes
                assert sum(instruction in json.dumps(item) for item in resumes) == 1, resumes
                history = turn['__texeed_steering_history_v1']
                assert len(history) == 1 and history[0]['Prompt'] == instruction, history
            durable = conversation['__texeed_followups_v1']['Items']
            assert len(durable) == 2 and all(item['State'] == 'accepted' for item in durable), durable
            assert [record['Id'] for record in durable] == [turn['__texeed_steering_history_v1'][0]['Id']
                                                         for turn in turns]
            return json.loads((run / 'metrics.json').read_text())
        if expected_requests == 3:
            assert conversation['Draft'] == 'independent current draft'
            assert [turn['Prompt'] for turn in turns] == ['initial run', 'queued 1', 'queued 2 revised']
            assert turns[1]['EndReason'] == 'user' and '__texeed_followups_v1' not in conversation
        else:
            assert conversation['Draft'] == '' and [turn['Prompt'] for turn in turns] == ['initial run']
        return json.loads((run / 'metrics.json').read_text())
    finally:
        server.shutdown()
        worker.join()
        server.server_close()


def compare(bridge, output, baseline, dotnet, rounds, shared_bridge=False, steering=False):
    output.mkdir(parents=True, exist_ok=True)
    builds = Path(tempfile.mkdtemp(prefix='benchmark-', dir=output.resolve()))
    old = builds / 'previous'
    old.mkdir()
    old = mac_history.export_build(baseline, old)
    old_runtime = old / 'bridge'
    with ThreadPoolExecutor(max_workers=3) as pool:
        baseline_build = pool.submit(build, old, old, True)
        active_build = pool.submit(build, ROOT, builds, True)
        bridge_build = None if shared_bridge else pool.submit(
            subprocess.run, [dotnet, 'build', 'src/TeXeed.Mac.Bridge/TeXeed.Mac.Bridge.csproj',
                             '-c', 'Release', '-r', 'osx-arm64', '-o', old_runtime], cwd=old, check=True)
        baseline_app = baseline_build.result()
        candidate_app = active_build.result()
        if bridge_build:
            bridge_build.result()
    old_view = old / 'src/TeXeed.Mac/Sources/TeXeedMac/AIWorkspaceView.swift'
    previous_requests = 3 if 'onEnqueue' in old_view.read_text() else 1
    compare_apps(bridge, builds, baseline, dotnet, rounds, baseline_app, candidate_app,
                 bridge if shared_bridge else old_runtime / 'TeXeed.Mac.Bridge', previous_requests, steering)


def compare_apps(bridge, builds, baseline, dotnet, rounds, baseline_app, candidate_app, old_bridge, previous_requests=3,
                 steering=False):
    versions = [('previous', baseline_app, old_bridge, previous_requests), ('candidate', candidate_app, bridge, 3)]
    rows = []
    for count in range(rounds + 2):
        for name, executable, backend, requests in (versions if count % 2 == 0 else reversed(versions)):
            metrics = run(backend, builds / name, executable, measuring=not steering,
                          expected_requests=4 if steering else requests, steering=steering,
                          verify_steering_notice=name == 'candidate', record_handoff=steering)
            rows.append(dict(version=name, round=count + 1, warmup=count < 2, **metrics))
    medians = {}
    for name, _, _, _ in versions:
        samples = [row for row in rows if row['version'] == name and not row['warmup']]
        medians[name] = {key: round(statistics.median(row[key] for row in samples), 2)
                         for key in samples[0] if key not in ('version', 'round', 'warmup')}
    result = dict(baseline=baseline, sharedBridge=bridge.resolve() == old_bridge.resolve(), macOS=subprocess.check_output(['sw_vers', '-productVersion'], text=True).strip(),
                  hardware=subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip(),
                  swift=subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True).splitlines()[0],
                  dotnet=subprocess.check_output([dotnet, '--version'], text=True).strip(), medians=medians, samples=rows)
    (builds / 'performance.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(medians, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bridge', type=Path)
    parser.add_argument('--output', type=Path, default=ROOT / 'artifacts/ai-queue-native')
    parser.add_argument('--benchmark', metavar='BASELINE', help='Pair the same normal send with a historical source revision')
    parser.add_argument('--shared-bridge', action='store_true',
                        help='Use one verified-identical backend for both source revisions')
    parser.add_argument('--annotation-only', action='store_true', help='Send just a selected source excerpt')
    parser.add_argument('--steering', action='store_true', help='Click real AppKit steer and convert controls against local SSE')
    parser.add_argument('--dotnet', default='dotnet')
    parser.add_argument('--rounds', type=int, default=5)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error('--rounds must be at least one')
    if args.annotation_only:
        run(args.bridge, args.output, annotation_only=True, expected_requests=1)
    elif args.benchmark:
        compare(args.bridge, args.output, args.benchmark, args.dotnet, args.rounds, args.shared_bridge, args.steering)
    else:
        run(args.bridge, args.output, steering=args.steering, expected_requests=4 if args.steering else 3)
