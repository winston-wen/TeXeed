'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:876,height:777},reducedMotion:'reduce'});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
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
  const waiting=await read();
  assert.equal(waiting.text,'等待 AI 响应');
  assert.ok(Math.abs(waiting.height-43.5)<.6&&Math.abs(waiting.y-109.913)<.12,JSON.stringify(waiting));
  assert.ok(Math.abs(waiting.dot[0]-134.667)<.15&&Math.abs(waiting.dot[1]-119.32)<.65,JSON.stringify(waiting.dot));
  assert.deepEqual(waiting.dot.slice(2),[13,13]);assert.equal(waiting.animation,'thinking-blink');
  assert.equal(waiting.rule,1);
  await page.evaluate(()=>setPendingStatus(running,'正在生成回复'));
  const generating=await read();
  assert.equal(generating.text,'正在生成回复');assert.ok(generating.same);
  assert.deepEqual(generating.reader,waiting.reader);
  await page.evaluate(()=>setPendingStatus(running,'1 秒后重试'));
  assert.equal((await read()).text,'1 秒后重试');
  await page.emulateMedia({reducedMotion:'no-preference'});
  assert.equal((await read()).animation,'thinking-breathe');
  const short='正在压缩工作上下文（已完成 1/3）';
  const retry='正在压缩工作上下文（已完成 0/3） · 第 2 段：网络连接中断，1 秒后重试 · 第 1 次';
  for(const [width,text,left,height] of [
   [300,short,268.65,43.5],[299,short,63,70],[290,short,63,70],[280,short,63,70],
   [300,retry,102.93,96.5],[420,retry,202.17,70],[560,retry,63,70],[420,short,268.65,43.5]
  ]){
   await page.setViewportSize({width,height:777});
   await page.evaluate(text=>setPendingStatus(running,text),text);
   const box=await read();
   assert.ok(box.same&&box.x===56&&box.width===width-74&&box.height===height,JSON.stringify(box));
   assert.ok(Math.abs(box.dot[0]-left)<.1&&Math.abs(box.dot[1]-box.y-height+33.6)<.1,JSON.stringify(box.dot));
   assert.deepEqual(box.dot.slice(2),[13,13]);
  }
  await page.setViewportSize({width:876,height:777});
  await page.evaluate(()=>{
   const t=running.turn;t.answer='已完成。';t.answeredAt='2026-12-07T05:01:00Z';running=null;renderTurns();
  });
  assert.equal(await page.locator('#thread .thinking-dot').count(),0);
  assert.match(await live.textContent(),/答复/);
  console.log(JSON.stringify({waiting,generating,completed:true}));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
