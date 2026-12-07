'use strict';
const assert=require('node:assert/strict');
const {writeFileSync}=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const [before,output,baseline='4b82c15a']=process.argv.slice(2);
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const pages={};
  for(const [label,entry] of Object.entries({before,candidate:path.join(__dirname,'index.html')})){
   const page=await browser.newPage({viewport:{width:898,height:760}});
   const cdp=await page.context().newCDPSession(page);
   await page.goto(pathToFileURL(path.resolve(entry)).href+'?test=1');
   await cdp.send('Performance.enable');
   await page.evaluate(async()=>{
    await document.fonts.ready;
    current().turns=Array.from({length:12},(_,i)=>({
     id:'measured-'+(i+1),question:'问题 '+(i+1),
     answer:Array.from({length:i===6?44:12},(_,p)=>'第 '+(i+1)+' 轮第 '+(p+1)+' 段，实际可见正文。').join('\n\n'),
     collapsed:i>=1&&i<=3||i===5,foldGroup:i>=1&&i<=3?'2-4':null,
     sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:00Z'
    }));
    current().draft='未发送的草稿';
    current().reading={top:0};renderConversation();
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
   });
   pages[label]={page,cdp};
  }
  const pairs=[];
  for(let i=0;i<9;i++){
   const sample={},labels=Object.keys(pages);
   for(const label of i%2?labels.reverse():labels){
    const {page,cdp}=pages[label];
    await cdp.send('HeapProfiler.collectGarbage');
    await cdp.send('HeapProfiler.startSampling',{samplingInterval:4096,
     includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
    const cpu=async()=>1000*(await cdp.send('Performance.getMetrics')).metrics.find(row=>row.name==='TaskDuration').value;
    const start=await cpu();
    const run=await page.evaluate(async()=>{
     const region=$('reader'),top=region.getBoundingClientRect().top;
     const position=$('measured-7').getBoundingClientRect().top-top+region.scrollTop+496;
     current().reading={top:position,turnId:'measured-7',turnOffset:496};
     const began=performance.now();renderConversation();const dispatched=performance.now();
     await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
     const bounds=region.getBoundingClientRect();
     const visibleControls=[...region.querySelectorAll('button,[role=button]')].filter(el=>{
      const box=el.getBoundingClientRect();return box.width&&box.top<bounds.bottom&&box.bottom>bounds.top;
     }).length;
     return {dispatchMs:dispatched-began,settledMs:performance.now()-began,visibleControls,
      y:$('measured-7').getBoundingClientRect().top-bounds.top,draft:$('composer').value};
    });
    assert.ok(Math.abs(run.y+496)<1);
    assert.equal(run.draft,'未发送的草稿');
    const cpuMs=await cpu()-start;
    const {profile}=await cdp.send('HeapProfiler.stopSampling');
    sample[label]={...run,cpuMs,sampledBytes:profile.samples.reduce((n,s)=>n+s.size,0)};
   }
   if(i>=2)pairs.push(sample);
  }
  writeFileSync(output,JSON.stringify({baseline,chromium:browser.version(),
   scenario:'12 rounds, native turn 7 at -496px; same-width layout and restore, two warmup pairs and seven alternating measured pairs.',pairs},null,2)+'\n');
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
