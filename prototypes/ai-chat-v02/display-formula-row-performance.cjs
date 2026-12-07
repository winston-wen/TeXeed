'use strict';
const assert=require('node:assert/strict');
const {writeFileSync}=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const [before,output,baseline='f785ee26']=process.argv.slice(2);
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
    current().turns=[{id:'math-rows',question:'核对行间公式',answer:Array.from({length:18},(_,n)=>
     '本段的说明，前置文字。\n\n$$ z_{'+n+'}=a+b \\label{eq'+n+'} $$\n\n后记公式 \\eqref{eq'+n+'}。').join('\n\n')}];
    current().draft='未发送的草稿';
    renderConversation();
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
   });
   pages[label]={page,cdp};
  }
  const pairs=[];
  for(let i=0;i<9;i++){
   const pair={},order=Object.keys(pages);
   for(const label of i%2?order.reverse():order){
    const {page,cdp}=pages[label];
    await page.setViewportSize({width:898,height:760});
    await cdp.send('HeapProfiler.collectGarbage');
    await cdp.send('HeapProfiler.startSampling',{samplingInterval:4096,
     includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
    const cpu=async()=>1000*(await cdp.send('Performance.getMetrics')).metrics.find(row=>row.name==='TaskDuration').value;
    const startCpu=await cpu();
    const elapsed=await page.evaluate(()=>performance.now());
    await page.setViewportSize({width:542,height:760});
    const metrics=await page.evaluate(async()=>{
     const dispatch=performance.now();
     await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
     const viewport=$('reader').getBoundingClientRect();
     const visible=[...document.querySelectorAll('#math-rows .equation')].filter(row=>{
      const box=row.getBoundingClientRect();return box.top<viewport.bottom&&box.bottom>viewport.top;
     }).length;
     return {dispatch,settled:performance.now(),visible,draft:$('composer').value};
    });
    assert.equal(metrics.draft,'未发送的草稿');
    const cpuMs=await cpu()-startCpu;
    const {profile}=await cdp.send('HeapProfiler.stopSampling');
    pair[label]={dispatchMs:metrics.dispatch-elapsed,settledMs:metrics.settled-elapsed,visibleRows:metrics.visible,cpuMs,
     sampledBytes:profile.samples.reduce((n,s)=>n+s.size,0)};
   }
   if(i>=2)pairs.push(pair);
  }
  writeFileSync(output,JSON.stringify({baseline,chromium:browser.version(),
   scenario:'18 display formula rows, resize the panel from 876 to 520 DIP, wait two frames, seven interleaved pairs.',pairs},null,2)+'\n');
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
