#!/usr/bin/env python3
import argparse, base64, hashlib, json, os, re, statistics, subprocess, tempfile, uuid
from pathlib import Path

here=Path(__file__).resolve().parent
p=argparse.ArgumentParser()
p.add_argument('repo',type=Path)
p.add_argument('bridge',type=Path)
p.add_argument('--variants',nargs='+',choices=('base','candidate'),default=('base','candidate'))
p.add_argument('--scenarios',nargs='+',choices=('cold','switch','race'),default=('cold','switch','race'))
p.add_argument('--pairs',type=int,default=0)
p.add_argument('--overlap-open',action='store_true')
args=p.parse_args()
bridge=args.bridge.resolve()
fixture=args.repo/'tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64'
pdf=base64.b64decode(fixture.read_text())
folder=here/('sample-'+uuid.uuid4().hex[:8])
folder.mkdir()
print(folder,flush=True)
def call(variant,mode,token):
    with tempfile.TemporaryDirectory(dir=here,prefix='fixture-') as temporary:
        root=Path(temporary).resolve()
        for case in 'ABC':
            main=root/case/'main.tex'
            main.parent.mkdir()
            main.write_text('\\documentclass{article}\n\\begin{document}\n' + case + ' fixture.\n\\end{document}\n')
            main.with_suffix('.pdf').write_bytes(pdf)
        extra=root/'A/extra.tex'
        extra.write_text('\\documentclass{article}\n\\begin{document}\nAuxiliary fixture.\n\\end{document}\n')
        extra.with_suffix('.pdf').write_bytes(pdf)
        suite='TeXeed.WindowLayoutProbe.'+uuid.uuid4().hex
        env=dict(os.environ,CFFIXED_USER_HOME=str(root),TEXEED_HOME=str(root/'core'),
                 TEXEED_DIAG_DEFAULTS=suite,TEXEED_PROBE_FIXTURE=str(root),
                 TEXEED_AUX_GATE=str(root/'gate'),TEXEED_MAC_BRIDGE=str(here/'bridge-gate.py'),
                 TEXEED_ORIGINAL_BRIDGE=str(bridge),TEXEED_OVERLAP_OPEN='1' if args.overlap_open else '0')
        try:
            r=subprocess.run([here/(variant+'.bin'),'--probe',mode],env=env,text=True,capture_output=True,timeout=30)
            (folder/(token+'-'+variant+'.log')).write_text(r.stdout+r.stderr)
            if r.returncode:
                raise RuntimeError(f'{mode}/{variant}: {r.stderr}')
            data=json.loads(r.stdout)
            if mode=='race' and args.overlap_open:
                assert (root/'gate.overlap').is_file() and (root/'gate.aux-result').is_file(), "Overlapping open was not exercised"
                data['confirmedAuxCompletedDuringReplacementOpen']=True
            print(variant,token,'exit',r.returncode,[(req['project'],req['sidebar'],req['rightTabs']) for req in data['requests']],flush=True)
            return data
        finally:
            subprocess.run(['/usr/bin/defaults','delete',suite],env=env,capture_output=True,timeout=7)
functional={}
for scenario in args.scenarios:
    functional[scenario]={variant:call(variant,scenario,scenario) for variant in args.variants}
pairs=[]
if args.pairs:
    variants=('base','candidate')
    call('base','cold','cold-warm')
    call('candidate','cold','cold-warm')
    for index in range(args.pairs):
        order=variants if index%2==0 else reversed(variants)
        pairs.append({v:call(v,'cold','cold-'+str(index+1)) for v in order})
    for key in pairs[0]['base']['timing']:
        before=[pair['base']['timing'][key] for pair in pairs]
        after=[pair['candidate']['timing'][key] for pair in pairs]
        print(key,statistics.median(before),statistics.median(after),statistics.median(b-a for a,b in zip(before,after)))
results={'functional':functional,'paired':pairs,
         'bridgeSHA256':hashlib.sha256(bridge.with_name(bridge.name+'.dll').read_bytes()).hexdigest(),
         'pdfSHA256':hashlib.sha256(pdf).hexdigest()}
(folder/'results.json').write_text(json.dumps(results,indent=2)+'\n')
