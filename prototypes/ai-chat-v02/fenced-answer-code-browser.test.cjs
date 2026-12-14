'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const fixture=fs.readFileSync(path.join(__dirname,'../../tests/TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md'),'utf8').trimEnd();
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const before=['甲段在代码前','乙段在短','丙段位于'],after=['乙段在短','丙段位于','丁段在超长'];
const merged=fixture.match(/```[^\n]*\n([\s\S]*?)\n```/g).map(f=>f.split('\n').slice(1,-1).join('\n'));
async function seed(page,theme) {
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;
  const con=current();con.draft='保留草稿';con.turns=[{id:'fenced',question:'验证围栏',answer,
   sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}
async function layouts(page){
 return page.evaluate(({before,after})=>{
  const scope=document.querySelector('#fenced .answer'),body=scope.closest('article').querySelector('.answer');
  const paragraphs=[...body.querySelectorAll('.passage-body>p')];
  const read=(prefix)=>paragraphs.find(p=>p.textContent.startsWith(prefix)).getBoundingClientRect();
  return [...body.querySelectorAll('.passage-body>pre')].map((pre,i)=>{
   const code=pre.querySelector('code'),style=getComputedStyle(pre),rect=pre.getBoundingClientRect();
   const t=code.firstChild,characters=t.textContent,lines=[];
   const walker=document.createRange();
   for(let pos=0;pos<characters.length;pos++){
    if(characters[pos]==='\n')continue;
    walker.setStart(t,pos);walker.setEnd(t,pos+1);
    const r=walker.getBoundingClientRect(),prev=lines[lines.length-1];
    if(!prev||Math.abs(r.y-prev.y)>.1)lines.push({y:r.y,text:'',x:r.x,start:pos});
    lines[lines.length-1].text+=characters[pos];
   }
   const context=document.createElement('canvas').getContext('2d');
   const face=getComputedStyle(code);context.font=face.fontSize+' '+face.fontFamily;
   walker.setStart(t,0);walker.setEnd(t,1);
   const asc=context.measureText(characters[0]).fontBoundingBoxAscent;
   const localBaseline=walker.getBoundingClientRect().top-rect.top+asc;
   const sel=window.getSelection();sel.removeAllRanges();walker.selectNodeContents(code);sel.addRange(walker);
   const copied=sel.toString();sel.removeAllRanges();
   return {w:rect.width,h:rect.height,x:rect.x,codeX:lines[0].x,
    pad:style.padding,bg:style.backgroundColor,pt:style.fontSize,lh:style.lineHeight,
    radius:style.borderRadius,scroll:[pre.scrollWidth,pre.clientWidth],before:rect.top-read(before[i]).bottom,
    after:read(after[i]).top-rect.bottom,localBaseline,lines:lines.map(l=>({...l,y:l.y-lines[0].y})),copied};
  });
 },{before,after});
}
async function verify(browser,theme,width){
 const page=await browser.newPage({viewport:{width,height:727}}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));await page.goto(url);await seed(page,theme);
 const rows=await layouts(page);
 assert.equal(rows.length,3);
 if(!process.env.TEXEED_CODE_RAW){
  const guide=require('../../tests/performance-baselines/macos-ai-reader-code-wrap-20261214/fences.json').layout[width];
  for(const [i,row] of rows.entries()){
   assert.equal(row.pt,'14px');assert.equal(row.lh,'23px');assert.equal(row.pad,'14px');assert.equal(row.radius,'8px');
   assert.equal(row.bg,theme==='dark'?'rgb(64, 56, 56)':'rgb(234, 238, 242)');
   assert(Math.abs(row.codeX-row.x-14)<.05);
   assert(Math.abs(row.before-10)<.1);assert(Math.abs(row.after-14)<.1);assert(Math.abs(row.localBaseline-26.987)<.15);
   assert.equal(row.scroll[0],row.scroll[1]);assert.equal(row.copied.trimEnd(),merged[i]);
   assert.equal(row.w,guide.surface);
  }
  assert.deepEqual(rows.map(r=>r.h),guide.heights.map(Math.round));
  assert.deepEqual(rows[2].lines.map(l=>l.start),guide.starts);
  assert.deepEqual(rows[1].lines.map(l=>l.y),[0,23,69,115]);
 }
 const code=page.locator('#fenced .answer pre').last();
 await code.scrollIntoViewIfNeeded();const rect=await code.boundingBox();
 const reader=page.locator('#reader'),port=await reader.boundingBox();
 const y=Math.min(rect.y+rect.height/2,port.y+port.height-20);
 await page.mouse.move(rect.x+30,y);await page.mouse.click(rect.x+30,y);
 const focusBefore=await page.evaluate(()=>document.activeElement.className);
 const scroll=await reader.evaluate(el=>el.scrollTop);
 await page.mouse.wheel(500,0);await page.waitForTimeout(80);
 const horizontal=await reader.evaluate(el=>el.scrollTop);
 await page.mouse.wheel(0,90);await page.waitForTimeout(80);
 const vertical=await reader.evaluate(el=>el.scrollTop);
 await page.keyboard.press('Tab');
 const tab=await page.evaluate(()=>document.activeElement.className);
 if(!process.env.TEXEED_CODE_RAW){
  assert.equal(horizontal,scroll);assert.notEqual(vertical,horizontal);
  assert.match(focusBefore,/\banswer\b/);assert.match(tab,/\bturn-footer\b/);
  assert.deepEqual(errors,[]);
 }
 const menuChecks={};
 if(!process.env.TEXEED_CODE_RAW){
  const pre=code.locator('code');
  await pre.click({button:'right',position:{x:4,y:8}});
  assert.equal(await page.locator('#copy-selection').isDisabled(),true);
  assert.equal(await page.locator('#copy-answer').isEnabled(),true);
  menuChecks.contextCopy=await page.evaluate(()=>context.paragraph);
  assert.equal(menuChecks.contextCopy,merged[2]);
  await page.keyboard.press('Escape');
  await pre.evaluate(el=>{
   const range=document.createRange(),t=el.lastChild;range.selectNodeContents(el);
   if(t.nodeType===Node.TEXT_NODE&&t.data.endsWith('\n'))range.setEnd(t,t.length-1);
   const sel=window.getSelection();sel.removeAllRanges();sel.addRange(range);
  });
  await pre.click({button:'right',position:{x:4,y:8}});
  assert.equal(await page.locator('#copy-selection').isEnabled(),true);
  menuChecks.selectedCopy=await page.evaluate(()=>context.copyQuote);
  assert.equal(menuChecks.selectedCopy,merged[2]);
  await page.keyboard.press('Escape');
 }
 const draft=await page.evaluate(()=>current().draft);assert.equal(draft,'保留草稿');
 await page.close();return {width,theme,rows,focusBefore,scroll,horizontal,vertical,tab,errors,menuChecks};
}
async function measure(page){
 await page.setViewportSize({width:876,height:727});
 const start=await page.evaluate(()=>({ms:performance.now(),heap:performance.memory.usedJSHeapSize}));
 await seed(page,'dark');
 const entry=await page.evaluate(t=>{
  document.querySelector('#fenced pre').getBoundingClientRect();return performance.now()-t;
 },start.ms);
 const ready=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  return performance.now()-t;
 },start.ms);
 const resize=await page.evaluate(()=>performance.now());await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({entry,ready,resize,start})=>{
  document.querySelector('#fenced pre').getBoundingClientRect();
  const sync=performance.now()-resize;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const port=document.querySelector('#reader').getBoundingClientRect(),nodes=[...document.querySelectorAll('#fenced button,#fenced a,[role="scrollbar"]')];
  const controls=nodes.filter(el=>{const rect=el.getBoundingClientRect();return rect.width&&rect.top<port.bottom&&rect.bottom>port.top;}).length;
  return {entry,ready,resizeSync:sync,resizeReady:performance.now()-resize,controls,netHeapBytes:performance.memory.usedJSHeapSize-start.heap};
 },{entry,ready,resize,start});
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  const baseline=process.env.TEXEED_FENCED_CODE_BASELINE;
  if(!baseline){
   const all=[];for(const theme of ['dark','light'])for(const width of [876,450])all.push(await verify(browser,theme,width));
   console.log(JSON.stringify(all));
  } else {
   const old=await browser.newPage(),current=await browser.newPage(),pairs=[];
   await old.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');await current.goto(url);
   for(let i=0;i<8;i++){
    const order=i%2?[['candidate',current],['before',old]]:[['before',old],['candidate',current]],pair={};
    for(const [name,page] of order)pair[name]=await measure(page);
    if(i)pairs.push(pair);
   }
   fs.writeFileSync(process.env.TEXEED_FENCED_CODE_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
