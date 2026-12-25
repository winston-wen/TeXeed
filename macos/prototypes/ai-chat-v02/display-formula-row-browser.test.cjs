'use strict';
const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:898,height:760}});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(async()=>{
   await document.fonts.ready;
   current().turns=[{id:'display-row',question:'校对公式行框',answer:
    '子段回源点，带编号的行间公式。\n\n$$ z=a+b \\label{mark} $$\n\n下一段使用 \\eqref{mark}。'}];
   current().draft='保留草稿';renderConversation();
  });
  for(const width of [898,542]){
   await page.setViewportSize({width,height:760});
   const result=await page.locator('#display-row .equation').evaluate(row=>{
    const region=row.getBoundingClientRect(),math=row.querySelector('.math').getBoundingClientRect(),label=row.querySelector('.equation-number');
    const range=label.getBoundingClientRect(),before=row.closest('.passage').previousElementSibling.getBoundingClientRect();
    const next=row.closest('.passage').nextElementSibling.getBoundingClientRect();
    const boxes={inset:math.left-region.left,top:math.top-region.top,bottom:region.bottom-math.bottom,
     preceding:region.top-before.bottom,following:next.top-region.bottom,
     right:region.right-range.right,tagCenter:range.top+range.height/2-region.top-region.height/2};
    const dark=getComputedStyle(label).color;
    document.documentElement.dataset.theme='light';
    const light=getComputedStyle(label).color;
    document.documentElement.dataset.theme='dark';
    return {...boxes,dark,light};
   });
   assert.ok(Math.abs(result.inset-72)<0.5&&Math.abs(result.right-22)<0.5,JSON.stringify(result));
   assert.ok(Math.abs(result.top-6)<0.5&&Math.abs(result.bottom-6)<0.5,JSON.stringify(result));
   assert.ok(Math.abs(result.preceding-10)<0.5&&Math.abs(result.following-10)<0.5,JSON.stringify(result));
   assert.ok(Math.abs(result.tagCenter)<0.5,JSON.stringify(result));
   assert.equal(result.dark,'rgb(195, 183, 184)');
   assert.equal(result.light,'rgb(101, 109, 118)');
  }
  const row=page.locator('#display-row .equation');
  await row.evaluate(node=>{
   document.getElementById('reader').focus();
   const selection=getSelection(),range=document.createRange();
   range.selectNode(node.querySelector('.math'));
   selection.removeAllRanges();selection.addRange(range);
  });
  await page.waitForFunction(()=>document.querySelector('#display-row .equation').classList.contains('reading-selected'));
  const tint=()=>row.evaluate(node=>{
   const overlay=getComputedStyle(node,'::after');
   return {visible:overlay.display!=='none'&&overlay.content!=='none',tint:overlay.backgroundColor,right:overlay.right,pointer:overlay.pointerEvents};
  });
  assert.deepEqual(await tint(),{visible:true,tint:'color(srgb 0.658824 0.780392 0.980392 / 0.35)',right:'22px',pointer:'none'});
  await page.evaluate(()=>{document.documentElement.dataset.theme='light';});
  assert.equal((await tint()).tint,'color(srgb 0.0352941 0.411765 0.854902 / 0.35)');
  await page.locator('#composer').focus();
  assert.equal((await tint()).visible,false);
  assert.equal(await page.locator('#composer').inputValue(),'保留草稿');
  console.log('PASS formula row geometry, caption colors, whole-row selection and composer focus');
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
