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
 await page.locator("#reader").evaluate(t=>t.scrollTop=0);await page.waitForTimeout(80);
}
async function measure(page,mode){
 const answer=page.locator('#fenced .answer');
 const cases=[[23,'Up',true,2],[23,'Down',true,2],[35,'Right',false,4],[37,'Left',false,4],
  [35,'Right',true,3],[41,'Left',true,3],[61,'Right',false,2],[0,'Left',false,2],[36,'Up',true,1],[36,'Down',true,1],
  [23,'Down',false,4],[43,'Up',false,3],[35,'Down',false,2],[36,'Up',false,1],
  [16,'Right',true,2],[21,'Left',true,2],[61,'Right',true,2],[0,'Left',true,2]];
 const trials=cases.map(([start,key,ctrl,count])=>[start,ctrl,Array(count).fill(key)]);
 if(mode==='home'){
  trials.length=0;
  const long=n=>78+n;
  for(const start of [0,16,17,23,35,36,37,43,54,55,56,61,...[0,91,95,96,97,150,160,161,162].map(long)])
   for(const key of ['Home','End'])trials.push([start,false,[key]]);
  for(const start of [16,35,36,54,55,long(88),long(246)])
   for(const key of ['Home','End'])trials.push([start,false,['Right',key]]);
  for(const start of [0,1,4,15,16,17,18,19,20,21,22,35,36,37,38,41,54,55,56,57,61,...[88,89,90,159,160,161].map(long)])
   trials.push([start,false,['End','End','Home']]);
  for(const start of [0,17,36,37,55])
   for(const key of ['Up','Down'])trials.push([start,false,['End',key]]);
 }else if(mode==='direction'){
  trials.length=0;
  for(const start of [0,4,16,17,21,23,35,36,37,41,43,54,55,56,61])
   for(const key of ['Up','Down'])trials.push([start,false,[key]]);
  for(const start of [17,36,37,55,56])
   for(const delta of [-1,1])
    for(const key of ['Up','Down'])trials.push([start+delta,false,[delta<0?'Right':'Left',key]]);
 }
 const trace=[];
 for(const [start,control,keys] of trials){
  await answer.evaluate((a,start)=>{
   a.focus({preventScroll:true});
   getSelection().collapse(a.querySelectorAll('pre code')[start>=78?2:1].firstChild,start>=78?start-78:start);
  },start);
  for(const key of keys){
   await page.keyboard.press((control?'Control+':'')+'Shift+'+(key==='Home'||key==='End'?key:'Arrow'+key));
   await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
   trace.push(await answer.evaluate(a=>{
    const s=getSelection(),data=new DataTransfer();
    a.dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
    const p=[...a.querySelectorAll('.passage-body > :is(p,pre)')];
    const text=i=>sourceTextNodes(p[i])[0];
    function index(node,n){
     if(node===text(3))return n;
     if(node===text(2))return n-text(2).length-2;
     if(node===text(4))return n+63;
     if(node===text(5))return n+65+text(4).length;
     return [node?.nodeName,n,node?.textContent.slice(0,8)];
    }
    return {range:[index(s.anchorNode,s.anchorOffset),index(s.focusNode,s.focusOffset)],copy:data.getData('text/plain'),
     offset:document.querySelector('#reader').scrollTop,focus:document.activeElement===a};
   }));
  }
 }
 return trace;
}
(async()=>{
 const browser=await chromium.launch();
 try{
  const page=await browser.newPage({viewport:{width:876,height:839}});
  await seed(page);
  for(const mode of ['keys','direction','home']){
   // The DOM exposes only one collapsed caret per hard break. Exercise
   // the other visual position with a real Shift+Right selection.
   const ref=mode==='home'?require('../../tests/performance-baselines/macos-ai-fence-home-20261214/kuma.json'):mode==='direction'
    ?require('../../tests/performance-baselines/macos-ai-fence-direction-20261214/kuma.json').filter((_,i)=>i>=60||i%4<2)
    :require('../../tests/performance-baselines/macos-ai-fence-keys-20261214/kuma.json');
   const trace=await measure(page,mode);
   assert.equal(trace.length,ref.length);
   trace.forEach(({range,copy,offset,focus},i)=>{
    assert.deepEqual({range,copy},ref[i],'key '+i);
    assert.equal(offset,0);
    assert.ok(focus);
   });
  }
  assert.equal(await page.locator('#composer').inputValue(),'保留草稿');
 }finally{await browser.close();}
})();
