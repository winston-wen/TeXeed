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
        const page=await browser.newPage({viewport:{width:876,height:777},reducedMotion:'reduce'});
        const root=arm==='before'?process.argv[2]:'prototypes/ai-chat-v02';
        await page.goto(pathToFileURL(path.resolve(root,'index.html')).href+'?test=1');
        const centers=await page.evaluate(async()=>{
          await document.fonts.ready;
          return ['options-button','composer-steer','composer-enqueue','send','stop'].map(id=>{
            const button=document.getElementById(id);
            button.disabled=false;
            button.addEventListener('click',event=>event.stopImmediatePropagation(),true);
            const r=(id==='stop'?document.getElementById('send'):button).getBoundingClientRect();
            return [r.x+12,r.y+12];
          });
        });
        const c=await page.context().newCDPSession(page);
        await c.send('Performance.enable');
        const read=async()=>Object.fromEntries((await c.send('Performance.getMetrics')).metrics.map(x=>[x.name,x.value]));
        const frame=()=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
        await c.send('HeapProfiler.collectGarbage');
        const start=await read(), t=performance.now();
        for(const [index,point] of centers.entries()){
          if(index===4)await page.evaluate(()=>{document.getElementById('send').hidden=true;document.getElementById('stop').hidden=false;});
          await page.mouse.move(...point);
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
          retained:gc.JSHeapUsedSize-start.JSHeapUsedSize,visible:await page.locator('.composer-shell .icon-button:visible').count()};
        await page.close();
      }
      if(i)pairs.push(pair);
    }
    console.log(JSON.stringify({browser:browser.version(),pairs},null,2));
  } finally {await browser.close();}
})();
