#!/usr/bin/env python3
"""Exercise the live AI Settings pane across project tab and application lifetimes."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import runpy
import shutil
import subprocess
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SWIFT = Path('src/TeXeed.Mac/Sources/TeXeedMac')
BUILD = runpy.run_path(str(HERE.parent / 'markdown_live_native/run.py'))['build_probe']
BUILD.__globals__['HERE'] = HERE
MODES = ('x', 'file', 'key', 'split', 'auth-pending', 'auth-callback',
         'welcome-project', 'welcome-auth', 'quit-auth')
FOCUS_MODES = ('wizard-focus', 'welcome-wizard-focus')
AGY_MODE = 'welcome-agy'


def build(output, revision=None):
    label = 'baseline' if revision else 'candidate'
    source = output / f'{label}-product'
    source.mkdir()
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, SWIFT), cwd=ROOT)
        subprocess.run(['tar', '-xf', '-', '-C', source], input=archive, check=True)
    else:
        shutil.copytree(ROOT / SWIFT, source / SWIFT)
    delegate = source / SWIFT / 'AppDelegate.swift'
    base = delegate.read_text()
    settings = 'AISettingsView(modelDirectory: models)'
    if base.count(settings) != 1:
        raise ValueError('The AppDelegate settings constructor changed')
    delegate.write_text(base.replace(settings, 'AISettingsView(modelDirectory: models, openAuthorization: SettingsTabProbe.openBrowser)'))
    return BUILD(source, output / label, 'Probe.swift',
                 ('-O', '-j6', '-module-cache-path', str(output / 'module-cache')), foreground=False)


def trial(binary, work, bridge, mode, *, baseline=False, agy_fixture=None):
    project = work / 'project'
    project.mkdir(parents=True)
    tex = project / 'main.tex'
    tex.write_text('\\documentclass{article}\n\\begin{document}\nAI settings tab fixture.\n\\end{document}\n')
    home, core = work / 'mac-home', work / 'core'
    home.mkdir()
    (core / 'ai').mkdir(parents=True)
    profiles = core / 'ai/mac-profiles.json'
    profiles.write_text(json.dumps({
        'Profiles': [dict(Id='existing', Name='现有连接', Kind='magpie',
                          BaseUrl='http://127.0.0.1:1/v1', Model='fixture', ReasoningEffort='high')],
        'ActiveProfileId': 'existing',
    }, ensure_ascii=False))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(core), TEXEED_MAC_BRIDGE=str(bridge))
    if mode == AGY_MODE:
        fixture = work / 'agy fixture'
        shutil.copyfile(agy_fixture, fixture)
        fixture.chmod(0o700)
        env['TEXEED_TEST_AGY'] = str(fixture)
    flags = ['--baseline'] if baseline else []
    call = subprocess.run([binary, '--probe', mode, tex, profiles, *flags], env=env,
                          capture_output=True, text=True, timeout=55)
    (work / 'native.log').write_text(call.stdout + call.stderr)
    if call.returncode:
        raise RuntimeError(call.stdout + call.stderr)
    return json.loads(call.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bridge', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=ROOT / 'artifacts/macos-ai-settings-tab-lifecycle')
    parser.add_argument('--baseline')
    parser.add_argument('--baseline-probe', type=Path)
    parser.add_argument('--candidate-probe', type=Path)
    parser.add_argument('--modes', nargs='+', choices=MODES + FOCUS_MODES + (AGY_MODE,), default=MODES)
    parser.add_argument('--agy-fixture', type=Path, default=HERE.parent / 'fixtures/agy_acp.py',
                        help='Synthetic ACP CLI for the welcome-agy scenario')
    parser.add_argument('--pairs', type=int, default=0)
    args = parser.parse_args()
    if args.pairs and not (args.baseline or args.baseline_probe):
        parser.error('paired observations require a baseline')
    if AGY_MODE in args.modes and not args.agy_fixture.is_file():
        parser.error('welcome-agy requires a synthetic --agy-fixture')
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='settings-tab-', dir=args.output.resolve()))
    print('Evidence:', output, flush=True)
    candidate = args.candidate_probe or build(output)
    baseline = args.baseline_probe or (build(output, args.baseline) if args.baseline else None)
    bridge = args.bridge.resolve(strict=True)
    versions = [('baseline', baseline), ('candidate', candidate)] if baseline else [('candidate', candidate)]
    evidence = dict(bridgeSHA256=sha256(bridge.read_bytes()).hexdigest(), baseline=args.baseline, results={})
    if AGY_MODE in args.modes:
        assembly = bridge.with_name(bridge.name + '.dll')
        evidence['environment'] = {
            'fixtureSHA256': sha256(args.agy_fixture.read_bytes()).hexdigest(),
            'bridgeAssemblySHA256': sha256(assembly.read_bytes()).hexdigest() if assembly.is_file() else None,
            'macOS': subprocess.check_output(['sw_vers', '-productVersion'], text=True).strip(),
            'hardware': subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip(),
            'swift': subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True).splitlines()[0],
        }
    for mode in args.modes:
        samples = []
        for index in range(args.pairs + 1):
            variants = versions[::-1] if index % 2 else versions
            results = {label: trial(binary, output / f'{mode}-{index}-{label}', bridge, mode,
                                    baseline=label == 'baseline', agy_fixture=args.agy_fixture)
                       for label, binary in variants}
            print('PASS', mode, index, results, flush=True)
            if not args.pairs or index:
                samples.append(results)
        evidence['results'][mode] = samples
    (output / 'observations.json').write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
