import json
import math
import struct
import sys
import zlib
from pathlib import Path

def png(path):
    b=Path(path).read_bytes()
    assert b[:8]==b'\x89PNG\r\n\x1a\n'
    compressed=[]; i=8
    while i<len(b):
        n,k=struct.unpack('>I4s',b[i:i+8]); v=b[i+8:i+8+n]; i+=12+n
        if k==b'IHDR':
            w,h,depth,ctype,_,_,interlace=struct.unpack('>2I5B',v)
            assert [depth,interlace]==[8,0],(w,h,depth,ctype)
            channels={2:3,6:4}[ctype]
        if k==b'IDAT':compressed.append(v)
    raw=zlib.decompress(b''.join(compressed)); row_size=w*channels
    def paeth(x,y,z):
        p=x+y-z; a,b,c=abs(p-x),abs(p-y),abs(p-z)
        return x if a<=b and a<=c else y if b<=c else z
    a=[]; previous=bytearray(row_size)
    for y in range(h):
        i=y*(row_size+1); mode=raw[i]; row=bytearray(raw[i+1:i+1+row_size])
        for j in range(row_size):
            x=row[j-channels] if j>=channels else 0
            y=previous[j]; z=previous[j-channels] if j>=channels else 0
            row[j]=(row[j]+(0,x,y,(x+y)//2,paeth(x,y,z))[mode])&255
        previous=row
        a.append([tuple(row[k:k+3]) for k in range(0,row_size,channels)])
    return w,h,a

def region(a,where,panel,ink,scale,ink_limits=None):
    x0,y0,x1,y1=where
    def similar(actual,target,r=8):return all(abs(x-y)<r for x,y in zip(actual,target))
    cloth={}; glyph={}; left=max(0,math.floor(x0+2*scale)); right=min(len(a[0]),math.ceil(x1-2*scale))
    for y in range(max(0,math.floor(y0)),min(len(a),math.ceil(y1))):
        window=a[y][left:right]
        n=sum(similar(p,panel) for p in window)
        if n>=max(1,(right-left)/5):cloth[y]=n
        n=sum(similar(p,ink,35) for p in window)
        if n>=1 and (ink_limits is None or ink_limits[0] <= y <= ink_limits[1]):glyph[y]=n
    if not cloth or not glyph:return {'requested':where,'panelRows':cloth,'inkRows':glyph}
    solid=[y for y,n in glyph.items() if n>(right-left)*.65]
    glyph_ink=[y for y in glyph if y not in solid]
    return {'surface':[min(cloth),max(cloth)],'allInk':[min(glyph),max(glyph)],
            'typographicInk':[min(glyph_ink),max(glyph_ink)] if glyph_ink else [],
            'underlineRows':solid,
            'topPt':(min(glyph)-min(cloth))/scale,'bottomPt':(max(cloth)-max(glyph))/scale}

verify = "--verify" in sys.argv[1:]
for stem in [word for word in sys.argv[1:] if word != "--verify"]:
    path=Path(stem); m=json.loads(Path(stem+'.json').read_text())
    w,h,a=png(stem+'.png')
    crop=m['capture']
    sx=w/crop[2]; sy=h/crop[3]
    print(stem,'scale',sx,sy,'capture',crop)
    samples={}
    for key in ('main.tex:29—31','readme.rs','main.tex'):
        d=m['rows'][key]; x,y,dx,dy=d['glyphs']
        expected=d['foreground']; panel=(64,56,56) if m['dark'] else (234,238,242)
        where=((x-crop[0])*sx,(y-crop[1]-12)*sy,(x+dx-crop[0])*sx,(y+dy-crop[1]+12)*sy)
        lower,upper=d['inkY']; ink_limits=((lower-crop[1]-2)*sy,(upper-crop[1]+4)*sy)
        samples[key]=region(a,where,panel,expected,sy,ink_limits)
        print(key,'ink',d['inkY'],'baseline=',d['baseline'],'font=',d['font'],'row=',d['line'],'hit=',d['hit'],samples[key])
    if verify:
        for code, sample in samples.items():
            low, high = sample['surface']
            if not (55 <= high - low + 1 <= 57 and min(sample['topPt'], sample['bottomPt']) >= 6
                    and abs(sample['topPt'] - sample['bottomPt']) <= 2):
                raise ValueError(f"{path}: imbalance around {code}: {sample}")
    m['pixels']=samples
    Path(stem+'-visual.json').write_text(json.dumps(m,indent=2,ensure_ascii=False)+'\n')
