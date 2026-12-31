'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:876,height:777}});
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const c=current();
   c.draft='';c.entries=[];
   c.turns=['first','second','later'].map((id,i)=>({
    id,question:'问题'+i,sentAt:'2026-12-07T00:59:00+08:00',answer:'',segments:[],incomplete:false,
    ...(i===2?{answer:'另一个问题的答复',answeredAt:'2026-12-07T01:00:00+08:00'}:
     {decision:{id:'choose-'+i,question:'选择方法',options:['推导','例子'],draft:i?'':'推导'}})
   }));
   persist();renderConversation();
  });
  const turn=page.locator('#second'),stop=page.locator('#stop'),send=page.locator('#send'),composer=page.locator('#composer');
  const confirm=turn.locator('[data-decision-action=confirm]'),end=turn.locator('[data-decision-action=cancel]');
  await page.evaluate(()=>document.fonts.ready);
  assert.equal(await page.locator('#thread .thinking-dot').count(),2);
  assert.equal(await stop.getAttribute('aria-label'),'停止等待并结束本轮');
  assert.ok(await stop.isVisible()&&await confirm.isDisabled()&&await end.isEnabled());
  for(const w of [376,375,354,353,300,288,287,268,267,265,264,263,262,250,876]){
   await page.setViewportSize({width:w,height:777});
   await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
   const boxes=await turn.evaluate(t=>{
    const top=t.querySelector('.answer-time').getBoundingClientRect().top;
    return ['.thinking-label','[data-decision-action=confirm]','[data-decision-action=cancel]','.thinking-dot','.turn-footer .answer-divider'].map(q=>{
     const r=t.querySelector(q).getBoundingClientRect();return [r.left,r.top-top,r.width,r.height];
    });
   });
   const joined=w>=288;
   const expected=[[56,joined ? 0.75 : 0,111,26.5],[joined?175:64,joined?0:26.5,95,28],
    [w>=376?278:!joined&&w>=265?167:64,w>=376?0:joined?28:w>=265?26.5:54.5,80,28],
    [154,joined?10.12:9.37,13,13],[56,w>=376?44:joined?72:w>=265?70.5:98.5,w-74,1]];
   boxes.forEach((box,i)=>box.forEach((v,j)=>assert.ok(Math.abs(v-expected[i][j])<.12,JSON.stringify({w,boxes}))));
  }
  await composer.fill('另一条问题');assert.ok(await send.isVisible());
  await composer.fill('  ');assert.ok(await stop.isVisible());
  await page.evaluate(()=>{current().entries=[{id:'pending',selected:true,question:'批注',number:1}];renderEntries()});
  assert.ok(await send.isVisible());
  await page.evaluate(()=>{current().entries=[];renderEntries()});
  await stop.click();
  assert.equal(await page.locator('#thread .thinking-dot').count(),1);
  assert.equal(await turn.locator('.thinking-dot').count(),0);
  await composer.fill('保留草稿');
  const first=page.locator('#first [data-decision-action=cancel]');
  await first.focus();await page.keyboard.down('Space');
  await composer.focus();await page.keyboard.up('Space');
  assert.ok(await first.isVisible());
  await first.press('Space');
  await page.reload();
  assert.equal(await page.locator('#thread .thinking-dot').count(),0);
  assert.equal(await composer.inputValue(),'保留草稿');
  assert.deepEqual(await page.evaluate(()=>current().turns.map(t=>!!t.decisions?.at(-1)?.cancelled)),[true,true,false]);
  assert.deepEqual(errors,[]);
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1});
