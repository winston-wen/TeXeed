'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const fixture=fs.readFileSync(path.join(__dirname,'../../tests/TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md'),'utf8').trimEnd();
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
async function seed(page){
 await page.addInitScript(answer=>{
  const c={id:'fences',title:'围栏',permission:'只读',draft:'保留草稿',entries:[],next:1,
   turns:[{id:'fenced',question:'验证围栏',answer,segments:[],incomplete:false}]};
  localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
 },fixture);
 await page.goto(url);
 await page.locator('#fenced .answer pre').first().waitFor();
 await page.evaluate(()=>document.fonts.ready);
 await page.waitForTimeout(400);
 await page.locator("#reader").evaluate(t=>t.scrollTop=130);await page.waitForTimeout(80);
}
async function measure(page,reset){
 const answer=page.locator('#fenced .answer');
 const positions=await answer.evaluate(a=>{
  const [,py,long]=[...a.querySelectorAll('pre code')].map(c=>c.firstChild);
  return [['total',0],[', b)',0],['    result',1],['result',2],['a + b',6],['return',1],['# end',0],['0123456789ABCDEF',91],['beta',0],
   ...[95,96,150,162].map(i=>['0123456789ABCDEF',i])].map(([token,n],i)=>{
   const text=i<7?py:long,index=text.data.indexOf(token)+n;
   const range=document.createRange();range.setStart(text,index);range.setEnd(text,index+1);
   const r=range.getBoundingClientRect();
   return [r.x+(r.width?r.width/4:1),r.y+r.height/2];
  });
 });
 const trace=[];
 for(const [i,[x,y]] of positions.entries())for(const clickCount of [2,3]){
  if(reset)await page.evaluate(()=>getSelection().removeAllRanges());
  await page.mouse.click(x,y,{clickCount});
  await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
  trace.push(await answer.evaluate((a,i)=>{
   const selection=getSelection();if(!selection.rangeCount)throw Error('no selection at '+i);const r=selection.getRangeAt(0);
   const text=a.querySelectorAll('pre code')[i<7?1:2].firstChild;
   const data=new DataTransfer();
   a.dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
   return {range:[r.startOffset,r.endOffset],copy:data.getData('text/plain'),offset:document.querySelector('#reader').scrollTop,
    focus:document.activeElement===a,inside:r.startContainer===text&&r.endContainer===text};
  },i));
 }
 return trace;
}
(async()=>{
 const browser=await chromium.launch();
 try{
  const page=await browser.newPage({viewport:{width:876,height:727}});
  await seed(page);
  const trace=await measure(page,true);
  assert.deepEqual(await measure(page,false),trace);
  const ref=require('../../tests/performance-baselines/macos-ai-fence-clicks-20261214/kuma.json').flat();
  const blocks=Array.from(fixture.matchAll(/^`{3}[^\n]*\n([\s\S]*?)\n`{3}/gm),m=>m[1]);
  assert.equal(trace.length,ref.length);
  trace.forEach(({range,copy,offset,focus,inside},i)=>{
   assert.deepEqual(range,ref[i],'click '+i);
   assert.equal(copy,blocks[i<14?1:2].slice(...ref[i]));
   assert.ok(focus&&inside);
   assert.equal(offset,130);
  });
  assert.equal(await page.locator('#composer').inputValue(),'保留草稿');
 }finally{await browser.close();}
})();
