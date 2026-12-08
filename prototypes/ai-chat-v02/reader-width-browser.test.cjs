'use strict';
const assert=require('node:assert/strict'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:970,height:790}});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const text='单次读数先用适当的单位记录，再把结果连同有效位数写在同一条线上，并按测试次序读下去。';
   const table='| 项目 | '+('宽列分析'.repeat(49))+' |\n|---|---|\n| 记录 | '+text+' |';
   const blocks=Array.from({length:32},(_,i)=>{
    const title=i===23?'凤，缩放观测点':'测量点 '+(i+1);
    return [title+text.repeat(5),...(i%7===0?[table,'$$z^x=\\operatorname{Rec}(w\',c_x)$$']:[])].join('\n\n');
   });
   current().turns=[{id:'resize',question:'同一组记录',answer:blocks.join('\n\n')},
     {id:'second',question:'第二轮',answer:'柳，读下一组。'},{id:'third',question:'第三轮',answer:'竹，读第三组。'}];
   current().draft='未发送的原草稿';renderConversation();
  });
  await page.waitForFunction(()=>!restoring);
  await page.evaluate(()=>document.fonts.ready);
  const anchor=page.locator('#resize .passage p').filter({hasText:'凤，缩放观测点'});
  await anchor.evaluate(el=>el.scrollIntoView({block:'center'}));
  await page.waitForTimeout(150);
  const sample=()=>anchor.evaluate(el=>{
   const reader=$('reader'),viewport=reader.getBoundingClientRect();
   const first=Array.from($('thread').querySelectorAll('.passage p')).find(p=>{
    const box=p.getBoundingClientRect();
    return box.bottom>viewport.top&&box.top<viewport.bottom;
   });
   return {offset:reader.scrollTop,y:el.getBoundingClientRect().top,viewportY:viewport.top,viewportHeight:viewport.height,
           firstVisible:first?.textContent.slice(0,18)};
  });
  const before=await sample();
  await page.setViewportSize({width:520,height:790});
  await page.waitForTimeout(200);
  const narrow=await sample();
  assert.ok(Math.abs(narrow.offset-before.offset)<=1, JSON.stringify({before,narrow}));
  assert.ok(narrow.y>=narrow.viewportY+narrow.viewportHeight && narrow.firstVisible!==before.firstVisible,
            JSON.stringify({before,narrow}));
  await page.setViewportSize({width:970,height:790});
  await page.waitForTimeout(200);
  const restored=await sample();
  assert.ok(Math.abs(restored.offset-before.offset)<=1 && Math.abs(restored.y-before.y)<=1 &&
            restored.firstVisible===before.firstVisible, JSON.stringify({before,restored}));
  const viewport=await page.locator('#reader').boundingBox();
  await page.mouse.move(viewport.x+4,viewport.y+viewport.height/2);
  await page.mouse.wheel(0,48);
  await page.waitForTimeout(180);
  const moved=await sample();
  assert.ok(Math.abs(moved.offset-restored.offset-48)<=1, JSON.stringify({moved,restored}));
  await page.setViewportSize({width:520,height:790});
  await page.waitForTimeout(200);
  await page.setViewportSize({width:970,height:790});
  await page.waitForTimeout(200);
  const again=await sample();
  assert.ok(Math.abs(again.offset-moved.offset)<=1 && Math.abs(again.y-moved.y)<=1, JSON.stringify({moved,again}));
  await page.keyboard.press('Control+f');
  await page.waitForTimeout(150);
  const searchOpen=await sample();
  assert.equal(await page.locator('#search-input').evaluate(el=>el===document.activeElement),true);
  assert.ok(Math.abs(searchOpen.viewportY-again.viewportY-38.25)<=0.125 &&
            Math.abs(again.viewportHeight-searchOpen.viewportHeight-38.25)<=0.125 &&
            Math.abs(searchOpen.y-again.y)<=1,JSON.stringify({again,searchOpen}));
  await page.keyboard.press('Escape');
  await page.waitForTimeout(150);
  const searchClosed=await sample();
  assert.ok(Math.abs(searchClosed.viewportY-again.viewportY)<=0.125 &&
            Math.abs(searchClosed.y-again.y)<=1,JSON.stringify({again,searchClosed}));
  assert.equal(await page.locator('#composer').inputValue(),'未发送的原草稿');
  console.log(JSON.stringify({before,narrow,restored,moved,again,searchOpen,searchClosed}));
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
