#!/usr/bin/env python3
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import struct
import subprocess
import uuid

p = argparse.ArgumentParser()
p.add_argument('repo', type=Path)
p.add_argument('--pairs', default=0, type=int)
args = p.parse_args()
root = Path(__file__).resolve().parent
trial = root / ('trial-' + uuid.uuid4().hex[:8])
trial.mkdir()
project = trial / 'fixture' / 'main.tex'
project.parent.mkdir()
project.write_text('\\documentclass{article}\n\\begin{document}Frame audit.\\end{document}\n', encoding='utf8')
fixture = args.repo / 'tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64'
project.with_suffix('.pdf').write_bytes(base64.b64decode(fixture.read_text()))
bridge = root / 'B105-Runtime' / 'TeXeed.Mac.Bridge'
sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
probe_data = {}
print(trial, flush=True)

def run(label, version, flags=(), bitmap=False):
    folder = trial / label / version
    folder.mkdir(parents=True)
    home = folder / 'home'
    home.mkdir()
    suite = 'TeXeed.GeometryProbe.' + uuid.uuid4().hex
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(folder/'core'),
               TEXEED_MAC_BRIDGE=str(bridge), TEXEED_DIAG_PROJECT=str(project), TEXEED_DIAG_DEFAULTS=suite)
    image = folder/'backing.png'
    if bitmap:
        env['TEXEED_DIAG_BITMAP'] = str(image)
    try:
        result = subprocess.run([root/version/'probe', '--probe', *flags], env=env, capture_output=True, text=True, timeout=30)
        (folder/'stdout.log').write_text(result.stdout)
        (folder/'stderr.log').write_text(result.stderr)
        if result.returncode:
            raise RuntimeError(f'Failed {label}/{version} ({result.returncode}): {result.stderr}')
        data = json.loads(result.stdout)
        if bitmap and data.get('bitmap'):
            encoded = image.read_bytes()
            assert struct.unpack('>II', encoded[16:24]) == (data['bitmap']['width'], data['bitmap']['height'])
            data['bitmap']['sha256'] = sha(image)
        probe_data.setdefault(label, {})[version] = data
        return data
    finally:
        subprocess.run(['/usr/bin/defaults', 'delete', suite], env=env, capture_output=True, timeout=8)

def compare(label, flags=(), bitmap=False, reverse=False):
    for version in (('candidate', 'base') if reverse else ('base', 'candidate')):
        run(label, version, flags, bitmap)
    a, b = (probe_data[label][v] for v in ('base', 'candidate'))
    assert a['stages'] == b['stages'], f'stage geometry {label}'
    assert a['resizes'] == b['resizes'], f'delegate callback geometry {label}'
    assert a['nativeRequests'] == b['nativeRequests'], f'native full-screen request {label}'
    if 'bitmap' in a:
        assert {k:v for k,v in a['bitmap'].items() if k != 'sha256'} == {k:v for k,v in b['bitmap'].items() if k != 'sha256'}
    return a, b

compare('seed', ('--seed',))
for scenario, flags in [('normal', ()), ('saved-fullscreen', ('--saved-fullscreen',))]:
    a, b = compare(scenario, flags, bitmap=True)
    print(scenario, json.dumps({k:a[k] for k in ('stages','nativeRequests','contentChangesInCallback','bitmap')}),
          'bitmapsEqual', a['bitmap'] == b['bitmap'], flush=True)

series = {}
if args.pairs:
    for scenario, flags in [('normal', ()), ('saved-fullscreen', ('--saved-fullscreen',))]:
        compare(scenario + '-warm', flags)
        pairs=[]
        for pair in range(args.pairs):
            a, b = compare(f'{scenario}-{pair+1}', flags, reverse=bool(pair%2))
            pairs.append({'base': a['timing'], 'candidate': b['timing']})
        series[scenario] = pairs
        print(scenario, {key: [statistics.median(d['base'][key] for d in pairs),
                               statistics.median(d['candidate'][key] for d in pairs),
                               statistics.median(d['candidate'][key]-d['base'][key] for d in pairs)]
                         for key in pairs[0]['base']}, flush=True)

summary = {'source': '9be7bb53', 'system': platform.mac_ver()[0], 'machine': platform.machine(),
           'fixture': {'tex': sha(project), 'pdf': sha(project.with_suffix('.pdf'))},
           'bridgeDll': sha(bridge.with_name(bridge.name + '.dll')),
           'allProbes': probe_data, 'paired': series}
(trial/'results.json').write_text(json.dumps(summary, indent=2, ensure_ascii=False) + '\n', encoding='utf8')
