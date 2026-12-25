'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const ref=require('../../tests/performance-baselines/macos-ai-reader-math-height-20261214/kuma.json');
  const samples=require('../../tests/performance-baselines/macos-ai-reader-math-height-20261214/paragraphs.json');
  for(const [mode,first] of Object.entries(samples)){
  const page=await browser.newPage({viewport:{width:876,height:727}});
  await page.addInitScript(first=>{
   const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
   paragraphs.splice(0,8,...first);
   const answer=paragraphs.join('\n\n');
   const c={id:'reader-keys',title:'阅读',permission:'只读',draft:'原稿',entries:[],next:1,
    turns:[{id:'long-turn',question:'核对阅读',answer,segments:[],incomplete:false}]};
   localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
  },first);
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.locator('#long-turn .answer p').first().waitFor();
  await page.evaluate(()=>document.fonts.ready);
  await page.waitForTimeout(400);
  const boxes=await page.locator('#long-turn .answer p .math').evaluateAll(nodes=>nodes.map(node=>{
   const box=node.getBoundingClientRect(),strut=node.querySelector('.katex-html > .base > .strut').getBoundingClientRect();
   return [box.height,strut.height,box.top-strut.top];
  }));
  const expected=ref[mode].formulas;
  assert.equal(boxes.length,expected.length);
  for(const [index,[height,strut,top]] of boxes.entries()){
   assert.ok(Math.abs(height-strut-2)<.05 && Math.abs(top+1)<.05,JSON.stringify(boxes));
   assert.ok(Math.abs(height-expected[index][3])<2,JSON.stringify(boxes));
  }
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
  await page.close();
  }
 }finally{await browser.close();}
})();
