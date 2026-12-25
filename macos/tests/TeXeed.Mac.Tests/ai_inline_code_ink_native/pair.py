#!/usr/bin/env python3
"""Pairs a baseline and candidate inline/code real native draw on the same fixture."""
import argparse
import json
from pathlib import Path
from statistics import median
import subprocess
import sys

HERE=Path(__file__).resolve().parent
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('bridge',type=Path)
p.add_argument('before',type=Path)
p.add_argument('after',type=Path)
p.add_argument('out',type=Path)
p.add_argument('--pairs',type=int,default=7)
p.add_argument('--reference',default='8dd4d54e')
a=p.parse_args()
a.out.mkdir(parents=True,exist_ok=True)
a.out=a.out.resolve()
rows=[]
for i in range(a.pairs+1):
    step={}
    for side, probe in list(zip(('before','after'),(a.before,a.after)))[::1 if i%2 else -1]:
        capture=a.out/f'{i}-{side}'
        with capture.with_suffix('.stderr').open('w') as logs:
            subprocess.run([sys.executable,str(HERE/'run.py'),str(a.bridge.resolve()),str(probe.resolve()),
                            '--dark','--capture',str(capture),'--measure'], check=True, stderr=logs)
        sample=json.loads(capture.with_suffix('.json').read_text())
        sample['firstDrawMs']=sample['drawSamplesMs'][0]
        sample['warmDrawMs']=median(sample['drawSamplesMs'][1:])
        keys=['synchronousMs','settledMs','firstDrawMs','warmDrawMs','drawSamplesMs','heapBytes','drawHeapBytes','visibleControls','formulaResolved','formulaBox']
        step[side]={k:sample[k] for k in keys}
    rows.append(step)
    print('PASS pair',i,flush=True)
def stats(rows):
    fields=('synchronousMs','settledMs','firstDrawMs','warmDrawMs','heapBytes','drawHeapBytes','visibleControls')
    return {k: {s:median(row[s][k] for row in rows) for s in ('before','after')} |
       {'pairedDelta':median(row['after'][k]-row['before'][k] for row in rows)} for k in fields}
data={'variantSource':a.reference,
      'scene':'dark, window 870×620, 2× real native render, automatic TeX, source link and ordinary inline code',
      'metrology':'720 ms scheduled settling included; draw samples exclude capture generation and PNG serialization',
      'warmup':rows[0],'pairs':rows[1:],'stats':stats(rows[1:])}
(a.out/'paired.json').write_text(json.dumps(data,indent=2)+'\n')
print(json.dumps(data['stats'],indent=2))
