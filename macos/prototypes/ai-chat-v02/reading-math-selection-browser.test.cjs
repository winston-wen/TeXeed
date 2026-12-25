'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const ref=require('../../tests/performance-baselines/macos-ai-reader-math-selection-20261214/kuma.json');
  const samples=require('../../tests/performance-baselines/macos-ai-reader-math-selection-20261214/paragraphs.json');
  const first=samples;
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
  const boxes=await page.locator('#long-turn .answer p').evaluateAll(async ps=>{
   const boxes=[];
   for(const [i,p] of ps.slice(0,8).entries()){
    for(const part of i>=1&&i<=4?['whole','text','formula']:['whole']){
     const r=document.createRange(),formula=p.querySelector('.math');
     if(part==='formula')r.selectNode(formula);
     else r.selectNodeContents(part==='text'?formula.nextSibling:p);
     const s=getSelection();s.removeAllRanges();s.addRange(r);
     await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
     const css=getComputedStyle(p,'::after');
     boxes.push([css.left,css.top,css.width,css.height].map(x=>parseFloat(x)));
    }
   }
   return boxes;
  });
  console.log(boxes);
  assert.equal(boxes.length,ref.length);
  for(let i=0;i<boxes.length;i++){
   assert.ok(Math.abs(boxes[i][3]-ref[i][3])<2.5,JSON.stringify([i,boxes[i],ref[i]]));
   if(i<1||i>12||(i-1)%3)continue;
   const [whole,text,math]=boxes.slice(i,i+3);
   assert.equal(whole[1],text[1]);assert.equal(whole[1],math[1]);
   assert.ok(Math.abs(text[2]-36)<.1&&Math.abs(whole[2]-text[2]-math[2])<.1);
  }
  await page.evaluate(()=>getSelection().removeAllRanges());
  await page.waitForFunction(()=>!document.querySelector('.math-selection'));
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
  await page.close();
 }finally{await browser.close();}
})();
