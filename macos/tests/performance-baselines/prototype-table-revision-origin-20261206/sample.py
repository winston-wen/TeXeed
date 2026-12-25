import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess

p=argparse.ArgumentParser()
p.add_argument('--pairs',type=int,default=7)
args=p.parse_args()
root=Path(__file__).resolve().parent
program=root/'table-origin-browser.test.cjs'
samples={}
for label in ('current','legacy'):
    env=dict(os.environ,TEXEED_TABLE_ORIGIN_MEASURE='1',TEXEED_LEGACY_TABLE_ORIGIN='1' if label=='legacy' else '0')
    def run(version):
        stdout=subprocess.check_output(['node',program,root/version],env=env,text=True,timeout=18)
        return json.loads(stdout)
    warm={v:run(v) for v in ('old','new')}
    pairs=[]
    for index in range(args.pairs):
        order=('old','new') if not index%2 else ('new','old')
        pairs.append({v:run(v) for v in order})
    summary={}
    for key in ('synchronousMS','settledMS','netHeapBytes','visibleControls'):
        baseline=[row['old']['sample'][key] for row in pairs]
        candidate=[row['new']['sample'][key] for row in pairs]
        differences=[b-a for a,b in zip(baseline,candidate)]
        summary[key]=dict(old=statistics.median(baseline),new=statistics.median(candidate),
                          paired=statistics.median(differences),range=[min(differences),max(differences)])
    samples[label]=dict(warmup=warm,pairs=pairs,summary=summary)
    print(label,json.dumps(summary),flush=True)
(root/'paired.json').write_text(json.dumps(samples,indent=2,ensure_ascii=False)+'\n')
