'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const page=await browser.newPage({viewport:{width:876,height:727}});
  await page.addInitScript(()=>{
   const answer=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0')).join('\n\n');
   const c={id:'reader-keys',title:'阅读',permission:'只读',draft:'原稿',entries:[],next:1,
    turns:[{id:'long-turn',question:'核对阅读',answer,segments:[],incomplete:false}]};
   localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
  });
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  const area=page.locator('#reader');
  await page.locator('#long-turn .answer p').first().waitFor();
  await page.evaluate(()=>document.fonts.ready);
  await page.waitForTimeout(400);
  async function moveTo(y){
   await area.evaluate((t,y)=>t.scrollTop=y,y);
   await page.waitForTimeout(40);
  }
  async function point(i,n){
   return page.locator('#long-turn .answer p').nth(i-1).evaluate((p,n)=>{
    const r=document.createRange();
    r.setStart(p.firstChild,n);r.setEnd(p.firstChild,n+1);
    const box=r.getBoundingClientRect();
    return [box.left+1,box.top+box.height/2];
   },n);
  }
  const read=()=>area.evaluate(t=>{
   const s=getSelection(),r=document.createRange();
   r.setStart(s.focusNode,s.focusOffset);r.collapse(true);
   const box=r.getBoundingClientRect(),clip=t.getBoundingClientRect();
   return {value:s.toString(),top:box.top-clip.top,bottom:box.bottom-clip.bottom,y:t.scrollTop,
    focus:document.activeElement===t?'viewport':document.activeElement.matches('.question')?'question':'text'};
  });
  for(const direction of ['reverse','forward','empty']){
   await page.evaluate(()=>getSelection().removeAllRanges());
   await moveTo(1000);
   const a=await point(27,1),b=await point(28,5);
   if(direction==='empty')await page.mouse.click(...a);
   else{
    const reverse=direction==='reverse';
    await page.mouse.move(...(reverse?b:a));await page.mouse.down();
    await page.mouse.move(...(reverse?a:b),{steps:5});await page.mouse.up();
   }
   const before=await read();
   assert.equal(before.focus,'text');
   assert.equal(before.value.replace(/\n+/g,'\n'),direction==='empty'?'':'读段落 027\n阅读段落 ');
   await moveTo(3000);
   await page.keyboard.press(direction==='empty'?'PageUp':'PageDown');
   await page.waitForTimeout(160);
   const top=await read();
   assert.equal(top.value,before.value);
   assert.ok(Math.abs(top.top)<1,JSON.stringify(top));
   await moveTo(0);
   await page.keyboard.press(direction==='empty'?'ArrowDown':'ArrowUp');
   await page.waitForTimeout(160);
   const bottom=await read();
   assert.equal(bottom.value,before.value);
   assert.ok(Math.abs(bottom.bottom)<1,JSON.stringify(bottom));
   console.log(direction,top.y,bottom.y);
  }
  await moveTo(0);
  await page.locator('.question-text').click({position:{x:20,y:10}});
  for(const key of ['ArrowDown','PageDown','End','Control+End']){
   await page.keyboard.press(key);
   const result=await read();
   assert.equal(result.focus,'question');assert.equal(result.y,0);
  }
  await moveTo(1000);await page.keyboard.press('PageUp');await page.waitForTimeout(160);
  const q=await read();
  assert.ok(Math.abs(q.top)<1,JSON.stringify(q));
  for(const x of [4,25]){
   await moveTo(0);
   await area.click({position:{x,y:19}});
   await page.keyboard.press('PageDown');
   assert.ok(await area.evaluate(t=>t===document.activeElement&&t.scrollTop===t.clientHeight));
  }
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
  console.log('PASS drag direction, empty caret, question and gutter');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
