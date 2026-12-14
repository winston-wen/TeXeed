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
  const ref=require('../../tests/performance-baselines/macos-ai-reader-modifiers-20261214/kuma.json');
  const regular=['Shift+ArrowRight','Shift+ArrowDown','Control+ArrowRight','Control+ArrowDown','Control+Shift+ArrowRight','ArrowLeft','ArrowRight','Home','End'];
  const reverse=['Left','Right','Up','Down'].flatMap(key=>['Shift','Control','Control+Shift'].map(m=>m+'+Arrow'+key));
  await moveTo(1000);
  const a=await point(27,1),b=await point(28,5);
  for(const [group,keys] of Object.entries({caret:regular,forward:regular,reverse,first:Array(7).fill('Control+Shift+ArrowRight'),last:Array(6).fill('Control+Shift+ArrowLeft')})){
   for(const [i,key] of keys.entries()){
    if(!i||!['first','last'].includes(group)){
     await page.evaluate(()=>getSelection().removeAllRanges());
     if(group==='forward'||group==='reverse'){
      await page.mouse.move(...(group==='reverse'?b:a));await page.mouse.down();
      await page.mouse.move(...(group==='reverse'?a:b),{steps:5});await page.mouse.up();
     }else await page.mouse.click(...(group==='last'?b:a));
    }
    await page.keyboard.press(key);
    await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r()))));
    const actual=await area.evaluate(t=>{
     const s=getSelection(),ps=Array.from(t.querySelectorAll('.answer p'));
     const pos=(node,n)=>40+ps.indexOf(node.parentElement.closest('p'))*10+n;
     return [pos(s.anchorNode,s.anchorOffset),pos(s.focusNode,s.focusOffset),t.scrollTop,document.activeElement.matches('.answer')];
    });
    const expected=[group==='last'||group==='reverse'?315:301,ref[group][i],1000,true];
    assert.deepEqual(actual,expected,group+' '+i+' '+key+' '+JSON.stringify(actual));
   }
  }
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
