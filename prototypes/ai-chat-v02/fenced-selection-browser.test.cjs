'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const fixture=fs.readFileSync(path.join(__dirname,'../../tests/TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md'),'utf8').trimEnd();
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
async function seed(page,theme) {
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;
  const con=current();con.draft='保留草稿';con.turns=[{id:'fenced',question:'验证围栏',answer,
   sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}
async function measure(page){
 return page.locator('#fenced .answer').evaluate(async answer=>{
  const blocks=[...answer.querySelectorAll('.passage-body > :is(p,pre)')];
  const [first,tex,before,python,after,longCode]=blocks.map(p=>{
   const walker=document.createTreeWalker(p,NodeFilter.SHOW_TEXT);
   return walker.nextNode();
  });
  const empty=python.data.indexOf('\n\n')+1;
  const cases=[
   [python,0,python,python.data.trimEnd().length],[python,python.data.indexOf('result'),python,python.data.indexOf('return')+6],
   [python,python.data.indexOf('    '),python,python.data.indexOf('result')],
   [python,empty,python,empty+1],[before,2,after,2],[tex,0,tex,tex.data.trimEnd().length],[longCode,0,longCode,160]
  ];
  const rows=[];
  for(const [a,i,b,j] of cases)for(const reverse of [false,true]){
   getSelection().setBaseAndExtent(...(reverse?[b,j,a,i]:[a,i,b,j]));
   await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
   const data=new DataTransfer();
   answer.dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
   const rects=blocks.flatMap(p=>{
    const path=p.style.getPropertyValue('--line-path'),bounds=p.getBoundingClientRect(),base=blocks[0].getBoundingClientRect();
    return [...path.matchAll(/M([\d.-]+) ([\d.-]+)h([\d.-]+)v([\d.-]+)/g)]
     .map(([,x,y,w,h])=>[+x+bounds.left-base.left+48,+y-14+bounds.top-base.top+76.9,+w,+h]);
   });
   rows.push({rects,copy:data.getData('text/plain')});
  }
  return rows;
 });
}
(async()=>{
 const browser=await chromium.launch();
 try{
  for(const width of [876,450]){
   const page=await browser.newPage({viewport:{width,height:727}});
   await page.goto(url);await seed(page,'dark');
   const rows=await measure(page);
   const ref=require('../../tests/performance-baselines/macos-ai-fence-selection-20261214/'+(width===450?'kuma-450':'kuma')+'.json');
   const copies=require('../../tests/performance-baselines/macos-ai-fence-selection-20261214/copies.json');
   ref.forEach((boxes,i)=>{
    const {rects,copy}=rows[2*i];
    assert.deepEqual(rows[2*i],rows[2*i+1]);
    assert.equal(copy,copies[i]);
    assert.equal(rects.length,boxes.length);
    rects.forEach((r,j)=>r.forEach((x,k)=>assert.ok(Math.abs(x-boxes[j][k])<.05,[i,j,k,x,boxes[j][k]])));
   });
   await page.evaluate(()=>getSelection().removeAllRanges());
   await page.waitForFunction(()=>!document.querySelector('.line-selection'));
   assert.equal(await page.locator('#composer').inputValue(),'保留草稿');
   await page.close();
  }
 }finally{await browser.close();}
})();
