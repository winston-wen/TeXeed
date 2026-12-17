'use strict';
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
(async()=>{
  const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const pairs=[];
    for(let i=0;i<8;i++){
      const pair={};
      for(const arm of i%2?['candidate','before']:['before','candidate']){
        const page=await browser.newPage({viewport:{width:876,height:727},reducedMotion:'reduce'});
        const root=arm==='before'?process.argv[2]:'prototypes/ai-chat-v02';
        await page.goto(pathToFileURL(path.resolve(root,'index.html')).href+'?test=1');
        await page.evaluate(async()=>{
          await document.fonts.ready;
          for (const id of ['entries-button','attachments-button']){
            const button=document.getElementById(id);
            button.addEventListener('click',event=>event.stopImmediatePropagation(),true);
          }
        });
        const c=await page.context().newCDPSession(page);
        await c.send('Performance.enable');
        const read=async()=>Object.fromEntries((await c.send('Performance.getMetrics')).metrics.map(x=>[x.name,x.value]));
        const frame=()=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
        await c.send('HeapProfiler.collectGarbage');
        const start=await read(), t=performance.now();
        for(const width of [876,572,380,260,876]){
          await page.setViewportSize({width,height:727});
          await page.evaluate(n=>{
            document.getElementById('entries-button').textContent='引用 · '+n;
            document.getElementById('attachments-button').textContent='附件 · '+n;
          },width===876?0:128);
          await frame();
          const r=await page.locator('#entries-button').boundingBox();
          await page.mouse.move(r.x+10,r.y+12);
          await frame();
          await page.mouse.down();
          await frame();
          await page.mouse.up();
          await frame();
        }
        const ms=performance.now()-t,end=await read();
        await c.send('HeapProfiler.collectGarbage');
        const gc=await read();
        pair[arm]={ms,taskMs:1000*(end.TaskDuration-start.TaskDuration),bytes:end.JSHeapUsedSize-start.JSHeapUsedSize,
          retained:gc.JSHeapUsedSize-start.JSHeapUsedSize,visible:await page.locator('.composer-badges button:visible,.composer-toolbar :is(button,select,.usage,.composer-workspace):visible').count()};
        await page.close();
      }
      if(i)pairs.push(pair);
    }
    console.log(JSON.stringify({browser:browser.version(),pairs},null,2));
  } finally {await browser.close();}
})();
