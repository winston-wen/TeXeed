'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:970,height:690}});
  page.setDefaultTimeout(5000);
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const c=current(),math=Array.from({length:60},(_,i)=>'x_{'+i+'}').join('+');
   const row=Array.from({length:15},(_,i)=>'用于观察状态的表格列'+i);
   const table=[row,row.map(()=>'-'.repeat(3)),row].map(cells=>'| '+cells.join(' | ')+' |').join('\n');
   c.draft='保留草稿';c.turns=[{id:'rails',question:'这里是提问',answer:'## 标题\n\n前文。\n\n$$'+math+'$$\n\n'+table+'\n\n'+('段落需要留在视口中。\n\n').repeat(40),segments:[]}];
   state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};renderConversation();
  });
  await page.waitForFunction(()=>!restoring);
  const phase=()=>page.evaluate(()=>document.documentElement.dataset.readingThumb);
  async function slide(target,horizontal,marking){
   await target.scrollIntoViewIfNeeded();
   await target.evaluate((el,horizontal)=>{el[horizontal?'scrollLeft':'scrollTop']=0;},horizontal);
   await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>resolve())));
   const measurement=await target.evaluate((el,horizontal)=>{
    const r=el.getBoundingClientRect();
    return {x:horizontal?r.left+6:r.right-5,y:horizontal?r.bottom-4:r.top+6,
     overflows:horizontal?el.scrollWidth>el.clientWidth:el.scrollHeight>el.clientHeight};
   },horizontal);
   assert.equal(measurement.overflows,true);
   const queryStart=await target.evaluate((el,horizontal)=>el[horizontal?'scrollLeft':'scrollTop'],horizontal);
   let {x,y}=measurement;
   await page.mouse.move(x,y);await page.mouse.down();
   const initial=await phase();
   if(initial===undefined){
    console.error(await target.evaluate((el,{x,y})=>({x,y,rect:el.getBoundingClientRect().toJSON(),hit:document.elementFromPoint(x,y)?.outerHTML.slice(0,170),
     offsetHeight:el.offsetHeight,clientHeight:el.clientHeight,offsetWidth:el.offsetWidth,clientWidth:el.clientWidth,
     scrollLeft:el.scrollLeft,scrollWidth:el.scrollWidth,border:getComputedStyle(el).borderBottomWidth}),{x,y}));
   }
   assert.equal(initial,marking?'pen':'arrow');
   await page.mouse.move(x+(horizontal?1:0),y+(horizontal?0:1));
   await page.waitForTimeout(450);
   assert.equal(await phase(),marking?'pen':'grab');
   x+=horizontal?24:0;y+=horizontal?0:24;
   await page.mouse.move(x,y);
   assert.equal(await phase(),marking?'pen':'grabbing');
   const queryEnd=await target.evaluate((el,horizontal)=>el[horizontal?'scrollLeft':'scrollTop'],horizontal);
   assert.ok(queryEnd>queryStart+1,'the visible thumb must move actual document content');
   await page.mouse.up();
   assert.equal(await phase(),undefined);
  }
  const viewport=page.locator('#reader'),table=page.locator('#rails .table-wrap').first(),math=page.locator('#rails .equation > .math').first();
  await slide(viewport,false,false);
  await slide(table,true,false);
  await page.evaluate(()=>setAnswerMarking(true));
  await slide(math,true,true);
  await slide(viewport,false,false);
  assert.equal(await page.locator('#composer').inputValue(),'保留草稿');
  assert.deepEqual(errors,[]);
  console.log('PASS reading thumb arrow, hold, drag and release; marking overrides only nested rails');
 }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
