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
   paragraphs.splice(26,5,'甲乙丙丁戊己庚辛壬癸','短','壹贰叁肆伍陆柒捌玖拾','始'+'字'.repeat(95)+'终','前$x^2$后文');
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
  async function point(i,n){
   return page.locator('#long-turn .answer p').nth(i-1).evaluate((p,n)=>{
    const r=document.createRange();
    r.setStart(p.firstChild,n);r.setEnd(p.firstChild,n+1);
    const box=r.getBoundingClientRect();
    return [box.left+1,box.top+box.height/2];
   },n);
  }
  const trace=[],ref=require('../../tests/performance-baselines/macos-ai-reader-wrap-20261214/kuma.json');
  await moveTo(1000);
  async function observe(step){
   const data=await area.evaluate(t=>{
    const s=getSelection(),ps=Array.from(t.querySelectorAll('.answer p'));
    const node=s.focusNode,p=(node.parentElement.closest('p')||node.closest?.('p'));
    const para=ps.indexOf(p)+1;
    const data=new DataTransfer();
    if(para===31)t.dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
    return [para,s.focusOffset+(para===31&&node===p.lastChild?2:0),t.scrollTop,s.anchorOffset,data.getData('text/plain')];
   });
   trace.push([step,...data]);
  }
  async function run(p,n,keys){
   await page.evaluate(()=>getSelection().removeAllRanges());
   await page.mouse.click(...await point(p,n));
   await observe('click');
   for(const k of keys){
    await page.keyboard.press('Shift+Arrow'+k);
    await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
    await observe(k);
   }
  }
  await run(27,7,[...Array(5).fill('Down'),...Array(5).fill('Up')]);
  await run(27,7,['Down','Left','Down']);
  await run(31,0,['Right','Right','Right','Left','Left','Left']);
  const expected=ref.positions.map(([p,n],i)=>[p,n,1000,i<15?7:0,i<15?'':ref.clipboard[i-15]]);
  assert.deepEqual(trace.map(row=>row.slice(1)),expected);
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
