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
   const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
   paragraphs.splice(26,2,"阅读段落 Alpha beta-42, don't 中文。","下一段 Gamma");
   const answer=paragraphs.join('\n\n');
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
  async function point(i,n,f=.25){
   return (i?page.locator('#long-turn .answer p').nth(i-1):page.locator('.question-text p')).evaluate((p,[n,f])=>{
    const r=document.createRange();
    r.setStart(p.firstChild,n);r.setEnd(p.firstChild,n+1);
    const box=r.getBoundingClientRect();
    return [box.left+box.width*f,box.top+box.height/2];
   },[n,f]);
  }
  const trace=[];
  async function press(a,count,b,steps=1){
   await page.evaluate(()=>getSelection().removeAllRanges());
   const [x,y]=a;
   await page.mouse.move(x,y);
   for(let clickCount=1;clickCount<=count;clickCount++){
    await page.mouse.down({clickCount});
    if(b&&clickCount===count)await page.mouse.move(...b,{steps});
    await page.mouse.up({clickCount});
   }
   await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
   trace.push(await area.evaluate(t=>{
    const s=getSelection();
    return [s.toString(),s.anchorOffset,s.focusOffset,t.scrollTop,document.activeElement.matches('.answer,.question')];
   }));
  }
  await moveTo(1000);
  const alpha=await point(27,7),gamma=await point(28,4);
  for(const index of [1,3,4,7,13,15,16,18,21,23,26,27,28])await press(await point(27,index),2);
  await press(gamma,2);
  await press(alpha,3);
  await press(gamma,3);
  await moveTo(0);
  const q=await point(0,1);
  await press(q,2);await press(q,3);
  await moveTo(1000);
  for(let n=1;n<=3;n++){
   await press(alpha,n,gamma);await press(gamma,n,alpha);
  }
  await press(await point(27,1,.75),2);
  await press(await point(27,3,.75),2);
  const at=n=>n>=31?point(28,n-31):point(27,n);
  for(const [i,j] of [[7,9],[7,13],[7,14],[7,37],[13,7],[13,5],[37,7],[7,35],[35,7]]){
   await press(await at(i),1,await at(j),8);
  }
  const ref=require('../../tests/performance-baselines/macos-ai-reader-clicks-20261214/kuma.json');
  const expected=Object.entries(ref).map(([name,[a,b]])=>{
   const question=name==='question'||name==='wholeQuestion';
   const text=question?'核对阅读':"阅读段落 Alpha beta-42, don't 中文。\n\n下一段 Gamma";
   return [text.slice(Math.min(a,b),Math.max(a,b)),a>=31?a-31:a,b>=31?b-31:b,question?0:1000,true];
  });
  assert.deepEqual(trace,expected);
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
