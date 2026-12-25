'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const pairs=[];
  for(let i=0;i<8;i++){
   const pair={};
   for(const arm of i%2?['new','old']:['old','new']){
    const root=arm==='old'?process.argv[2]:'prototypes/ai-chat-v02';
    const page=await browser.newPage({viewport:{width:420,height:777},reducedMotion:'reduce'});
  await page.goto(pathToFileURL(path.resolve(root,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const c=current(),turn={id:'stop',question:'问题',sentAt:'2026-12-07T00:59:00+08:00',incomplete:true,endReason:'user',endedAt:'2026-12-07T01:00:00+08:00',answer:'',segments:[]};
   c.turns=[turn];c.draft='下一条草稿';renderTurns();
  });
  await page.evaluate(()=>document.fonts.ready);
  const footer=page.locator('#stop-divider');
  await footer.locator('.retry-turn').focus();
  const c=await page.context().newCDPSession(page);
  await c.send('Performance.enable');
  const sample=async()=>Object.fromEntries((await c.send('Performance.getMetrics')).metrics.map(x=>[x.name,x.value]));
  await c.send('HeapProfiler.collectGarbage');
  const before=await sample(),start=performance.now();
  const points=[];
  for(const width of [350,349,287,286,260,230,210,876]){
   await page.setViewportSize({width,height:777});
   await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
   points.push(await footer.evaluate(el=>{
    const stamp=el.querySelector('.reply-stamp'),button=el.querySelector('.retry-turn');
    return [stamp.getBoundingClientRect().width,button.getBoundingClientRect().x,button===document.activeElement];
   }));
  }
  assert.ok(points.every(p=>p[2]));
  const time=performance.now()-start,after=await sample();
  await c.send('HeapProfiler.collectGarbage');
  const gc=await sample(), count=await page.locator('#reader').evaluate(t=>[...t.querySelectorAll('button,textarea,input,[tabindex]')].filter(n=>{let r=n.getBoundingClientRect(),b=t.getBoundingClientRect();return r.width&&r.bottom>b.top&&r.top<b.bottom}).length);
  pair[arm]=[time,1000*(after.TaskDuration-before.TaskDuration),after.JSHeapUsedSize-before.JSHeapUsedSize,gc.JSHeapUsedSize-before.JSHeapUsedSize,count,points];
  await page.close();
  }if(i)pairs.push(pair)}
  console.log(JSON.stringify({browser:browser.version(),pairs}));
 }finally{await browser.close();}
})();
