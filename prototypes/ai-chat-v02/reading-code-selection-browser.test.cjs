'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const ref=require('../../tests/performance-baselines/macos-ai-reader-code-selection-20261214/kuma.json');
  const samples=require('../../tests/performance-baselines/macos-ai-reader-code-selection-20261214/paragraphs.json');
  for(const first of [samples,['前文粗体后文',...samples.slice(1)]]){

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
   const expected=require('../../tests/performance-baselines/macos-ai-reader-code-selection-20261214/copies.json');
   for(const [i,[paths,copy]] of rows.filter((r,i)=>!(i%2)).entries()){
    assert.equal(copy,expected[i]);
    const rects=paths.flatMap(path=>[...path.matchAll(/M([\d.-]+) ([\d.-]+)h([\d.-]+)v([\d.-]+)/g)]);
    assert.equal(rects.length,ref[i].length);
    rects.forEach(([,x,y,w,h],j)=>{
     const [left,,width,height]=ref[i][j];
     // With no strong span the paragraph itself carries the baseline offset.
     const shift=first===samples?0:(i===5||j===5?-1.55:2.177);
     assert.ok(Math.abs(+y+shift-(j?4:14))<.05&&Math.abs(+x+48-left)<.05,[i,j,x,y]);
     assert.ok(Math.abs(+w-width)<1&&Math.abs(+h-height)<.05,[i,j,w,h]);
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
