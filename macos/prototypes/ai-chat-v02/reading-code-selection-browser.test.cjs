'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  for(const mode of ['selection','plain','wrap']){
   const base='../../tests/performance-baselines/macos-ai-reader-code-'+(mode==='wrap'?'wrap':'selection')+'-20261214/';
   const ref=require(base+'kuma.json');
   const samples=require(base+'paragraphs.json');
   const first=mode==='plain'?['前文粗体后文',...samples.slice(1)]:samples;
   const page=await browser.newPage({viewport:{width:876,height:727}});
   await page.addInitScript(first=>{
    const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
    paragraphs.splice(0,8,...first);
    const answer=paragraphs.join('\n\n');
    const c={id:'reader-keys',title:'阅读',permission:'只读',draft:'原稿',entries:[],next:1,
     turns:[{id:'long-turn',question:'核对阅读',answer,segments:[],incomplete:false}]};
    localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
   },first);
   await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
   await page.locator('#long-turn .answer p').first().waitFor();
   await page.evaluate(()=>document.fonts.ready);
   await page.waitForTimeout(400);
   const offsets=await page.locator('#long-turn .answer p').evaluateAll(ps=>ps.slice(0,8).map(p=>
    p.getBoundingClientRect().top-ps[0].getBoundingClientRect().top));
   if(mode==='wrap'){
    const papers=await page.locator('#long-turn .answer p code').evaluateAll(codes=>{
     const origin=codes[0].closest('.answer').querySelector('p').getBoundingClientRect();
     return codes.flatMap(c=>[...c.getClientRects()].map(r=>[r.left-origin.left+48,r.top-origin.top+76.9,r.width,r.height]));
    });
    const boxes=require(base+'papers.json');
    assert.equal(papers.length,boxes.length);
    papers.forEach((r,i)=>r.forEach((v,k)=>assert.ok(Math.abs(v-boxes[i][k])<.06,[i,k,v,boxes[i][k]])));
   }
   const rows=await page.locator('#long-turn .answer p').evaluateAll(async ps=>{
    ps=ps.map(p=>p.querySelector(":scope > .reading-list-prose-ink")||p);
    const [a,b,c,d]=ps;
    const cases=ps.slice(0,8).map(p=>[p,0,p,p.childNodes.length]);
    for(const p of [b,c,d]){
     const code=p.querySelector('code');
     cases.push([code,0,code,code.childNodes.length]);
     if(p!==d)cases.push([p.lastChild,0,p.lastChild,2]);
    }
    cases.push([a.firstChild,2,ps[7].firstChild,3]);
    const rows=[];
    for(const [from,i,to,j] of cases){
     for(const reverse of [false,true]){
      const s=getSelection();s.setBaseAndExtent(...(reverse?[to,j,from,i]:[from,i,to,j]));
      await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
      const paths=ps.slice(0,8).map(root=>{
       const p=root.closest("p");
       if(!p.classList.contains('math-selection'))return p.style.getPropertyValue('--line-path');
       const [x,y,w,h]=['left','top','width','height'].map(k=>parseFloat(p.style.getPropertyValue('--selection-'+k)));
       return 'M'+x+' '+(y+14)+'h'+w+'v'+h;
      });
      const data=new DataTransfer();
      a.closest('.answer').dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
      rows.push([paths,data.getData('text/plain')]);
     }
    }
    return rows;
   });
   const expected=require(base+'copies.json');
   for(const [i,[paths,copy]] of rows.filter((r,i)=>!(i%2)).entries()){
    assert.equal(copy,expected[i]);
    const rects=paths.flatMap((path,n)=>[...path.matchAll(/M([\d.-]+) ([\d.-]+)h([\d.-]+)v([\d.-]+)/g)].map(m=>[n,...m.slice(1)]));
    assert.equal(rects.length,ref[i].length);
    rects.forEach(([n,x,y,w,h],j)=>{
     const [left,top,width,height]=ref[i][j];
     const origin=mode==='plain'?76.9+2.177:76.9;
     assert.ok(Math.abs(+y-14+offsets[n]+origin-top)<.06&&Math.abs(+x+48-left)<.05,[i,j,x,y,offsets[n],top]);
     assert.ok(Math.abs(+w-width)<1&&Math.abs(+h-height)<.05,[i,j,w,h]);
    });
   }
   if(mode==='wrap'){
    const pieces=await page.locator('#long-turn .answer p').nth(4).evaluate(async p=>{
     const root=p.querySelector('.reading-list-prose-ink'),text=root.querySelector('code').firstChild;
     const parts=[];
     for(const points of [[root,0,text,95],[text,91,root.lastChild,2],[text,91,text,95]]){
      getSelection().setBaseAndExtent(...points);
      await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
      const path=p.style.getPropertyValue('--line-path');
      parts.push([...path.matchAll(/h([\d.]+)v/g)].map(m=>+m[1]));
     }
     return parts;
    });
    const expectedWidths=[[4.3667,762.91,16.4067],[16.4067,261.8567],[16.4067,16.4067]];
    pieces.forEach((widths,i)=>{
     assert.equal(widths.length,expectedWidths[i].length);
     widths.forEach((w,j)=>assert.ok(Math.abs(w-expectedWidths[i][j])<.05,[i,j,w]));
    });
   }
   for(let i=0;i<rows.length;i+=2)assert.deepEqual(rows[i],rows[i+1]);
   await page.evaluate(()=>getSelection().removeAllRanges());
   await page.waitForFunction(()=>!document.querySelector('.line-selection'));
   assert.equal(await page.locator('#composer').inputValue(),'原稿');
   await page.close();
  }
 }finally{await browser.close();}
})();
