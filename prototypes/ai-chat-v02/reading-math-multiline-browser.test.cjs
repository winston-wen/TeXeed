'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const ref=require('../../tests/performance-baselines/macos-ai-reader-math-multiline-20261214/kuma.json');
  const samples=require('../../tests/performance-baselines/macos-ai-reader-math-multiline-20261214/paragraphs.json');
  const first=samples;
  const page=await browser.newPage({viewport:{width:876,height:727}});
  await page.addInitScript(first=>{
   const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
   paragraphs.splice(0,4,...first);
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
   const [a,b,c,d]=ps;
   const cases=[
    [b.firstChild,0,b.lastChild,70],[b.firstChild,38,b.lastChild,38],
    [b.firstChild,50,b.lastChild,38],[b.firstChild,38,b.lastChild,0],
    [a.firstChild,2,c.lastChild,1],[b.lastChild,33,d.firstChild,3]
   ];
   const rows=[];
   for(const [from,i,to,j] of cases){
    for(const reverse of [false,true]){
     const s=getSelection();s.setBaseAndExtent(...(reverse?[to,j,from,i]:[from,i,to,j]));
     await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
     const paths=ps.slice(0,4).map(p=>p.style.getPropertyValue('--line-path'));
     const data=new DataTransfer();
     a.closest('.answer').dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
     rows.push([paths,data.getData('text/plain')]);
    }
   }
   return rows;
  });
  const frac=' $\\dfrac{1}{2}$ ',sub=' $x_{\\dfrac{1}{2}}$ ';
  const full='乙'.repeat(50)+frac+'丙'.repeat(70);
  const expected=[full,'乙'.repeat(12)+frac+'丙'.repeat(38),frac+'丙'.repeat(38),'乙'.repeat(12)+frac,
   ' $x^2$ 后文\n'+full+'\n'+sub+'后','丙'.repeat(37)+'\n'+sub+'后文\n阅读段'];
  for(const [i,[paths,copy]] of rows.filter((r,i)=>!(i%2)).entries()){
   assert.equal(copy,expected[i]);
   const rects=paths.flatMap(path=>[...path.matchAll(/M([\d.-]+) ([\d.-]+)h([\d.-]+)v([\d.-]+)/g)]);
   assert.equal(rects.length,ref[i].length);
   rects.forEach(([,x,y,w,h],j)=>{
    const [left,,width,height]=ref[i][j];
    assert.ok(Math.abs(+x+48-left)<.05&&Math.abs(+w-width)<2&&Math.abs(+h-height)<2.5,[i,j,x,y,w,h]);
   });
  }
  for(let i=0;i<rows.length;i+=2)assert.deepEqual(rows[i],rows[i+1]);
  await page.evaluate(()=>getSelection().removeAllRanges());
  await page.waitForFunction(()=>!document.querySelector('.line-selection'));
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
  await page.close();
 }finally{await browser.close();}
})();
