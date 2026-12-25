'use strict';
const assert=require('node:assert/strict');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const {pathToFileURL}=require('node:url');
const path=require('node:path');

(async()=>{
 const browser=await chromium.launch();
 try{
  const page=await browser.newPage({viewport:{width:876,height:727}});
  const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
  const turns=[['第一问 abc','甲段 first\n\n乙段 second'],['第二问 def','丙段 third\n\n丁段 fourth']];
  await page.addInitScript(turns=>{
   const c={id:'selection',title:'独立选区',permission:'只读',draft:'保留原稿',entries:[],next:1,
    turns:turns.map(([question,answer],i)=>({id:'turn-'+i,question,answer,segments:[],incomplete:false}))};
   localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
  },turns);
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.waitForTimeout(350);
  const read=()=>page.evaluate(()=>{
   const data=new DataTransfer();
   document.activeElement.dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
   return [data.getData('text/plain'),document.querySelector('#reader').scrollTop];
  });
  const targets=[];
  for(const [i,pair] of turns.entries())for(const [j,value] of pair.entries()){
   const selector='#turn-'+i+(j?' .answer':' .question-text');
   await page.locator(selector).click({position:{x:20,y:12}});
   const expected=value.replaceAll('\n\n','\n')+'\n';
   targets.push(selector);
   for(const key of ['Control+a','Control+a','Meta+a']){
    await page.keyboard.press(key);
    assert.deepEqual(await read(),[expected,0],selector+' '+key);
   }
  }
  await page.waitForFunction(targets=>targets.every(s=>scopedReadingSelections.has(document.querySelector(s))),targets,{timeout:1500});
  assert.deepEqual(await page.evaluate(targets=>targets.map(s=>scopedReadingSelections.has(document.querySelector(s))),targets),targets.map(()=>true));
  await page.evaluate(paragraphs=>{
   current().turns=[{id:'long',question:'核对阅读',answer:paragraphs.join('\n\n'),segments:[],incomplete:false}];renderTurns();
  },paragraphs);
  await page.waitForTimeout(350);
  const area=page.locator('#reader');
  await area.evaluate(t=>t.scrollTop=1000);
  await area.click({position:{x:76,y:85}});
  for(let i=0;i<2;i++){
   await page.keyboard.press('Control+a');
   assert.deepEqual(await read(),[paragraphs.join('\n')+'\n',1000]);
  }
  await page.keyboard.press('PageDown');
  const gap=await area.evaluate(t=>t.getBoundingClientRect().bottom-t.querySelector('.answer').getBoundingClientRect().bottom);
  assert.ok(Math.abs(gap)<1,'selection end '+gap);
  await page.keyboard.press('Escape');
  assert.equal((await read())[0],paragraphs.join('\n')+'\n');
  assert.equal(await page.locator('#composer').inputValue(),'保留原稿');
  console.log('PASS scoped selections, private copy, deferred focus reveal');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
