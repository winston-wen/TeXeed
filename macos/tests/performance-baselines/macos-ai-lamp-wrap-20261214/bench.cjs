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
   const c=current(),turn={id:'live-status',question:'此处是等待中的提问。',sentAt:'2026-12-07T05:00:00Z',answer:'',segments:[]};
   c.turns=[turn];c.draft='保留下一条草稿';running={turn,pendingStatus:'等待 AI 响应'};renderTurns();
   window.statusFooter=document.getElementById('live-status-divider');
  });
  const live=page.locator('#live-status-divider');
  await page.evaluate(()=>document.fonts.ready);
  const read=()=>live.evaluate(node=>{
   const area=document.getElementById('reader').getBoundingClientRect(), box=node.getBoundingClientRect(),label=node.querySelector('.pending-label-text');
   const dot=node.querySelector('.thinking-dot'),dotBox=dot.getBoundingClientRect();
   const origin=document.getElementById('chat').getBoundingClientRect();
   return {x:box.x-origin.x,y:box.y-origin.y,width:box.width,height:box.height,reader:area.toJSON(),text:label.textContent, dot:[dotBox.x-origin.x,dotBox.y-origin.y,dotBox.width,dotBox.height],
      animation:getComputedStyle(dot).animationName,same:node===statusFooter,rule:node.querySelector('.answer-divider').getBoundingClientRect().height};
  });
  const c=await page.context().newCDPSession(page);
  await c.send('Performance.enable');
  const sample=async()=>Object.fromEntries((await c.send('Performance.getMetrics')).metrics.map(x=>[x.name,x.value]));
  await c.send('HeapProfiler.collectGarbage');
  const before=await sample(),start=performance.now();
  const points=[];
  const short='正在压缩工作上下文（已完成 1/3）';
  const retry='正在压缩工作上下文（已完成 0/3） · 第 2 段：网络连接中断，1 秒后重试 · 第 1 次';
  for(const [width,text] of [[300,short],[299,short],[290,short],[280,short],[300,retry],[420,retry],[560,retry]]){
   await page.setViewportSize({width,height:777});
   await page.evaluate(text=>{setPendingStatus(running,text);return new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)))},text);
   const box=await read();assert.ok(box.same);points.push([box.width,box.height,box.dot[0],box.dot[1]-box.y]);
  }
  const time=performance.now()-start,after=await sample();
  await c.send('HeapProfiler.collectGarbage');
  const gc=await sample(), count=await page.locator('#reader').evaluate(t=>[...t.querySelectorAll('button,textarea,input,[tabindex]')].filter(n=>{let r=n.getBoundingClientRect(),b=t.getBoundingClientRect();return r.width&&r.bottom>b.top&&r.top<b.bottom}).length);
  pair[arm]=[time,1000*(after.TaskDuration-before.TaskDuration),after.JSHeapUsedSize-before.JSHeapUsedSize,gc.JSHeapUsedSize-before.JSHeapUsedSize,count,points];
  await page.close();
  }if(i)pairs.push(pair)}
  console.log(JSON.stringify({browser:browser.version(),pairs}));
 }finally{await browser.close();}
})();
