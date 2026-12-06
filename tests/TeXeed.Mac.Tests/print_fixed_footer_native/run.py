#!/usr/bin/env python3
"""Repeat the temporary offscreen print container test without rendered pixels."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('repository', type=Path)
p.add_argument('--pairs', type=int, default=0)
p.add_argument('--binaries',type=Path, default=Path(__file__).resolve().parent)
p.add_argument('--output',type=Path,required=True)
args = p.parse_args()
fixture = args.repository.resolve()/'tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64'
out = args.output.resolve()
out.mkdir(parents=True, exist_ok=True)
raw = base64.b64decode(fixture.read_bytes())
baseline = 'e753bfbf'
fingerprint = hashlib.sha256(raw).hexdigest()
assert fingerprint == '52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f'

def repeat(label, variant):
    with tempfile.TemporaryDirectory(dir=out,prefix='input-') as temp:
        folder = Path(temp).resolve()
        document = folder/'MixedColors.pdf'
        document.write_bytes(raw)
        env = dict(os.environ, CFFIXED_USER_HOME=str(folder), TEXEED_HOME=str(folder/'core'))
        test = subprocess.run([args.binaries.resolve()/(variant+'.bin'),document],env=env,capture_output=True,text=True,timeout=22)
        (out/(label+'-'+variant+'.log')).write_text(test.stdout+test.stderr)
        assert test.returncode == 0, test.stderr
        assert document.read_bytes() == raw
        result = json.loads(test.stdout)
        assert result['softwareBitmapProduced'] is False and result['ownerSelectionPreserved'] is True
        print(label,variant,result['controls'],round(result['settledMS'],2),flush=True)
        return result

formal = []
if args.pairs:
    warmup={variant:repeat('warmup',variant) for variant in ('before','after')}
    for i in range(args.pairs):
        versions = ('before','after') if i%2==0 else ('after','before')
        formal.append({v:repeat('pair-'+str(i+1),v) for v in versions})
else:
    warmup={variant:repeat('geometry',variant) for variant in ('before','after')}
summary={}
if formal:
    for metric in ('openMS','geometryMS','settledMS','netHeapBytes','controls','nonHiddenControls'):
        before=[row['before'][metric] for row in formal]
        after=[row['after'][metric] for row in formal]
        delta=[y-x for x,y in zip(before,after)]
        summary[metric]=dict(beforeMedian=statistics.median(before),afterMedian=statistics.median(after),
                             pairedMedian=statistics.median(delta),range=[min(delta),max(delta)])
results=dict(os=platform.mac_ver()[0], machine=platform.machine(), baseline=baseline, fixtureSHA256=fingerprint,
             warmup=warmup, paired=formal, summary=summary)
(out/'samples.json').write_text(json.dumps(results,ensure_ascii=False,indent=2)+'\n')
print(json.dumps(summary,ensure_ascii=False,indent=2))
