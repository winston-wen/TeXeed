'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
// Historical KUMA window fixtures include 22 DIP outside AiPanel.
const panelWidth=windowWidth=>windowWidth-22;
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const reference=require('../../tests/performance-baselines/macos-ai-reading-quotes-20261207/kuma.json');
const fixture=fs.readFileSync(path.join(__dirname,'../../tests/TeXeed.Mac.Tests/ai_reading_quote_native/fixture.md'),'utf8').trimEnd();
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
async function seed(page,theme){
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;const c=current();c.draft='保留草稿';
  c.turns=[{id:'quotes',question:'核对引用段',answer,sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}
async function layout(page){
 return page.evaluate((names)=>{
  const answer=document.querySelector('#quotes .answer'),root=answer.querySelector('.passage-body>p').getBoundingClientRect();
  const blocks=[...answer.querySelectorAll('blockquote')].map(el=>{
   const r=el.getBoundingClientRect(),s=getComputedStyle(el);
   return {frame:[r.left-root.left+5,r.top-root.top,r.width,r.height],rule:s.borderLeftWidth,color:s.borderLeftColor,
     padding:[s.paddingLeft,s.paddingTop,s.paddingRight,s.paddingBottom]};
  });
  const paragraphs={},all=[...answer.querySelectorAll('.passage-body p')];
  const canvas=document.createElement('canvas').getContext('2d');
  for(const name of names){
   const p=all.find(el=>el.textContent.startsWith(name)),box=p.getBoundingClientRect(),style=getComputedStyle(p);
   const t=document.createTreeWalker(p,NodeFilter.SHOW_TEXT).nextNode(),range=document.createRange();
   canvas.font=style.fontSize+' '+style.fontFamily;
   range.setStart(t,0);range.setEnd(t,1);
   const first=range.getBoundingClientRect(),m=canvas.measureText(t.textContent[0]);
   paragraphs[name]={x:box.left-root.left+5,y:box.top-root.top,h:box.height,lines:Math.round(box.height/28.125),
     text:p.textContent,baseline:first.top-root.top+m.fontBoundingBoxAscent,
     inkX:first.x-root.left+5-m.actualBoundingBoxLeft,pointSize:style.fontSize};
  }
  return {blocks,paragraphs};
 },Object.keys(reference.paragraphs));
}
function near(a,b,label,tolerance=.15){assert(Math.abs(a-b)<tolerance,label+': '+a+' != '+b);}
async function verify(browser,theme,width){
 const page=await browser.newPage({viewport:{width:panelWidth(width),height:727}}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));await page.goto(url);await seed(page,theme);
 const measured=await layout(page);
 if(!process.env.TEXEED_QUOTE_RAW){
  assert.equal(measured.blocks.length,4);
  const color=reference.colors[theme].slice(1).match(/../g).map(value=>parseInt(value,16)).join(', ');
  measured.blocks.forEach((block,index)=>{
   block.frame.forEach((v,i)=>near(v,reference.frames[width][index][i],'frame '+index+'/'+i));
   assert.equal(block.rule,'3px');assert.equal(block.color,'rgb('+color+')');
   assert.deepEqual(block.padding,['14px','2px','0px','2px']);
  });
  for(const [label,values] of Object.entries(reference.paragraphs)){
   const p=measured.paragraphs[label];
   assert.equal(p.lines,values[width===876?3:4]);
   near(p.x,values[5],label+' left');
   assert.equal(p.pointSize,'18px');
   if(label!=='恢复正文')near(p.baseline,values[width===876?1:2],label+' baseline',.04);
   near(p.inkX,values[0],label+' ink',.04);
  }
  const outer=page.locator('#quotes .answer .passage-body > blockquote').last();
  const lead=outer.locator(':scope > p').first(),nested=outer.locator('blockquote p'),tail=outer.locator(':scope > p').last();
  await nested.click({button:'right',position:{x:5,y:8}});
  assert.equal(await page.locator('#copy-selection').isDisabled(),true);
  measured.contextParagraph=await page.evaluate(()=>context.paragraph);
  assert.equal(measured.contextParagraph,reference.crossLayerPlainText.split('\n')[1]);
  await page.keyboard.press('Escape');
  await outer.evaluate(root=>{
   const p=[...root.querySelectorAll(':scope > p')],sel=window.getSelection(),range=document.createRange();
   const first=document.createTreeWalker(p[0],NodeFilter.SHOW_TEXT).nextNode(),last=document.createTreeWalker(p[1],NodeFilter.SHOW_TEXT).nextNode();
   range.setStart(first,0);range.setEnd(last,last.length);
   sel.removeAllRanges();sel.addRange(range);
  });
  await lead.click({button:'right',position:{x:5,y:8}});
  assert.equal(await page.locator('#copy-selection').isEnabled(),true);
  measured.selection=await page.evaluate(()=>context.copyQuote);
  assert.equal(measured.selection,reference.crossLayerPlainText);
  await page.keyboard.press('Escape');
  assert((await tail.innerText()).startsWith('外层续句'));
 }
 measured.errors=errors;
 assert.deepEqual(errors,[]);
 assert.equal(await page.evaluate(()=>current().draft),'保留草稿');
 await page.close();return {theme,width,...measured};
}
async function measure(page){
 await page.setViewportSize({width:876,height:727});
 const start=await page.evaluate(()=>({ms:performance.now(),heap:performance.memory.usedJSHeapSize}));
 await seed(page,'dark');
 const entry=await page.evaluate(t=>{
  document.querySelector('#quotes blockquote').getBoundingClientRect();return performance.now()-t;
 },start.ms);
 const ready=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  return performance.now()-t;
 },start.ms);
 const resize=await page.evaluate(()=>performance.now());await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({entry,ready,resize,start})=>{
  document.querySelector('#quotes blockquote').getBoundingClientRect();
  const sync=performance.now()-resize;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const port=document.querySelector('#reader').getBoundingClientRect(),nodes=[...document.querySelectorAll('#quotes button,#quotes a,[role="scrollbar"]')];
  const controls=nodes.filter(el=>{const rect=el.getBoundingClientRect();return rect.width&&rect.top<port.bottom&&rect.bottom>port.top;}).length;
  return {entry,ready,resizeSync:sync,resizeReady:performance.now()-resize,controls,netHeapBytes:performance.memory.usedJSHeapSize-start.heap};
 },{entry,ready,resize,start});
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  const baseline=process.env.TEXEED_QUOTE_BASELINE;
  if(!baseline){
   const cases=[];for(const theme of ['dark','light'])for(const width of [876,450])cases.push(await verify(browser,theme,width));
   console.log(JSON.stringify(cases));
  } else {
   const old=await browser.newPage(),current=await browser.newPage(),pairs=[];
   await old.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');await current.goto(url);
   for(let i=0;i<8;i++){
    const order=i%2?[['candidate',current],['before',old]]:[['before',old],['candidate',current]],pair={};
    for(const [name,page] of order)pair[name]=await measure(page);
    if(i)pairs.push(pair);
   }
   fs.writeFileSync(process.env.TEXEED_QUOTE_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
