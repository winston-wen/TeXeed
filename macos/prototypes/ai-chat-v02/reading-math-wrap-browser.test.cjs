'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const ref=require('../../tests/performance-baselines/macos-ai-reader-math-wrap-20261214/kuma.json');
  for(let i=0;i<2;i++){

  const page=await browser.newPage({viewport:{width:876,height:727}});
  await page.addInitScript(i=>{
   const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
   paragraphs.splice(0,4,(i?'前**文**':'前文')+'$x^2$后文','甲'.repeat(100),'乙'.repeat(50)+'$x^2$'+'丙'.repeat(70),'丁'.repeat(90)+'$x^2$尾');
   paragraphs.splice(5,3,"$x^2$","$x^2$后文","前文$x^2$");const answer=paragraphs.join('\n\n');
   const c={id:'reader-keys',title:'阅读',permission:'只读',draft:'原稿',entries:[],next:1,
    turns:[{id:'long-turn',question:'核对阅读',answer,segments:[],incomplete:false}]};
   localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
  },i);
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.locator('#long-turn .answer p').first().waitFor();
  await page.evaluate(()=>document.fonts.ready);
  await page.waitForTimeout(400);
  const rows=await page.locator('#long-turn .answer p').evaluateAll(ps=>ps.slice(0,9).map(p=>{
   const node=p.querySelector('.reading-list-prose-ink')||p;
   const marker=document.createElement('span');marker.style='display:inline-block;width:0;height:0';node.prepend(marker);
   const b=p.getBoundingClientRect(), t=marker.getBoundingClientRect();marker.remove();
   return [t.y-ps[0].closest(".passage-body").getBoundingClientRect().top,b.height,t.x];
  }));
  const expected=ref.lines.filter(row=>row[1]===0);
  assert.equal(rows.length,expected.length);
  for(const [index,[y,height,x]] of rows.entries()){
   assert.ok(Math.abs(y-(expected[index][3]-76.9))<.03,JSON.stringify(rows));
   assert.equal(height,index>=1&&index<=3?84.375:28.125);
   assert.equal(x,rows[0][2]);
  }
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
  await page.close();
  }
 }finally{await browser.close();}
})();
