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
          const model=document.getElementById('model');
          model.replaceChildren(...Array.from({length:24},(_,i)=>new Option(i===2?
            'English Long Model Name 2026 中文测试模型超长名称 ABCDEFGHIJ':'Model '+i,String(i))));
          model.focus();
        });
        const c=await page.context().newCDPSession(page);
        await c.send('Performance.enable');
        const read=async()=>Object.fromEntries((await c.send('Performance.getMetrics')).metrics.map(x=>[x.name,x.value]));
        const frame=()=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
        await c.send('HeapProfiler.collectGarbage');
        const start=await read(), t=performance.now();
        await page.keyboard.press('F4');
        await frame();
        for(const key of ['PageDown','PageDown','PageDown','PageUp','PageUp','Home','End','Home']){
          await page.keyboard.press(key);
          await frame();
        }
        const visible=await page.locator('#composer-choice-list').evaluate(list=>{
          const box=list.getBoundingClientRect();
          return [...list.children].filter(row=>{
            const r=row.getBoundingClientRect();
            return r.bottom>box.top+1&&r.top<box.bottom-1;
          }).length;
        });
        await page.keyboard.press('Escape');
        await frame();
        const ms=performance.now()-t,end=await read();
        await c.send('HeapProfiler.collectGarbage');
        const gc=await read();
        pair[arm]={ms,taskMs:1000*(end.TaskDuration-start.TaskDuration),bytes:end.JSHeapUsedSize-start.JSHeapUsedSize,
          retained:gc.JSHeapUsedSize-start.JSHeapUsedSize,visible};
        await page.close();
      }
      if(i)pairs.push(pair);
    }
    console.log(JSON.stringify({browser:browser.version(),pairs},null,2));
  } finally {await browser.close();}
})();
