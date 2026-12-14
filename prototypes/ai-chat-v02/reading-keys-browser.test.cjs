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
  const {height,max,gap}=await area.evaluate(t=>{
   t.scrollTop=t.scrollHeight;
   return {height:t.clientHeight,max:t.scrollTop,gap:t.getBoundingClientRect().bottom-t.querySelector('.answer-divider').getBoundingClientRect().bottom};
  });
  assert.ok(Math.abs(gap-30)<1, 'bottom margin '+gap);
  const keys=['ArrowDown','ArrowDown','ArrowUp','PageDown','PageDown','PageUp','Space','Shift+Space','End','Home','Control+End','Control+Home'];
  const y=1016+height;
  const positions=[1016,1032,1016,y,y+height,y,y,y,y,y,max,0];
  for(const x of [74,4,700,25]){
   await area.evaluate(t=>{t.scrollTop=1000;});
   const point=await area.evaluate(t=>{
    const box=t.getBoundingClientRect();
    const row=[...t.querySelectorAll('.answer p')].find(p=>p.getBoundingClientRect().top>box.top+40);
    return [box.left,row.getBoundingClientRect().top+12];
   });
   await page.mouse.click(point[0]+x,point[1]);
   const outer=x<43;
   const check=async (key,y)=>{
    const state=await area.evaluate(t=>[document.activeElement===t?'viewport':document.activeElement.matches('.answer')?'text':document.activeElement.className,t.scrollTop]);
    assert.deepEqual(state,[outer?'viewport':'text',y],x+' '+key);
   };
   await check('click',1000);
   for(const [i,key] of keys.entries()){
    await page.keyboard.press(key);
    await page.waitForTimeout(30);
    await check(key,outer?positions[i]:1000);
   }
  }
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
  console.log('PASS reader focus, line and page keys, footer',height,max,gap);
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
