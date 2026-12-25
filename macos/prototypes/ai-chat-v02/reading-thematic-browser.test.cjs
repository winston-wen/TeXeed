'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
// Historical KUMA window fixtures include 22 DIP outside AiPanel.
const panelWidth=windowWidth=>windowWidth-22;
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const reference=require('../../tests/performance-baselines/macos-ai-reading-thematic-20261207/kuma.json');
const fixture=require('../../tests/TeXeed.Mac.Tests/ai_reading_thematic_native/fixture.json');
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const widths=[876,450];

async function seed(page,theme){
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;
  const c=current();c.draft='保留草稿';
  c.turns=[{id:'rules',question:'核对分隔线',answer,sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}

async function layout(page){
 return page.evaluate(()=>{
   const starts=['三横线上','三横线下','星线下','下划线下','列内线下','四格线下','引内线下','引用后','正文','标题后'];
   const answer=document.querySelector('#rules .answer'),origin=answer.querySelector('.passage-body>p').getBoundingClientRect();
   const texts=[...sourceTextNodes(answer)],ctx=document.createElement('canvas').getContext('2d');
   const bars=[...answer.querySelectorAll('hr')].map(el=>{
    const r=el.getBoundingClientRect(),c=getComputedStyle(el),stroke=parseFloat(c.borderBottomWidth);
    return {x:r.x-origin.x+5,y:r.bottom-origin.y-stroke/2,w:r.width,h:r.height,stroke,color:c.borderBottomColor,quote:!!el.closest('blockquote'),listOwner:el.dataset.readingListGroup!==undefined};
   });
   const rows=starts.map(find=>{
    const part=texts.find(t=>t.nodeValue.includes(find)),a=part.nodeValue.indexOf(find),r=document.createRange();r.setStart(part,a);r.setEnd(part,a+1);
    const box=r.getBoundingClientRect(),css=getComputedStyle(part.parentElement);
    ctx.font=css.fontSize+' '+css.fontFamily;
    return {label:find,x:box.x-origin.x+5,baseline:box.y-origin.y+ctx.measureText(find[0]).fontBoundingBoxAscent,node:part.nodeValue,scope:part.parentElement.closest('.passage')?.id};
   });
   const sel={};
   for(const [key,a,b] of [['正文三条线','三横线上','下划线下 D。'],['列表两空格','列内线上','列内线下 L1。'],
    ['列表四空格','四格线上','四格线下 M1。'],['引用','引内线上','引内线下 Q1。'],['Setext 对照','引用后','标题后 H。']]){
    const first=texts.find(t=>t.nodeValue.includes(a)),last=texts.find(t=>t.nodeValue.includes(b));
    const range=document.createRange();
    range.setStart(first,first.nodeValue.indexOf(a));range.setEnd(last,last.nodeValue.indexOf(b)+b.length);
    const live=window.getSelection();live.removeAllRanges();live.addRange(range);
    const clipboardData=new DataTransfer(),event=new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData});
    first.parentElement.dispatchEvent(event);
    sel[key]={text:clipboardData.getData('text/plain'),handled:event.defaultPrevented};
   }
   const heading=answer.querySelector('h2 .heading-toggle');
   return {rows,bars,sel,heading:heading?.textContent,headings:answer.querySelectorAll('h1,h2,h3,h4,h5,h6').length};
  });
}
function near(real,expected,label,tolerance=.065){assert(Math.abs(real-expected)<tolerance,label+': '+real+' != '+expected);}
async function verify(browser,theme,width){
 const page=await browser.newPage({viewport:{width:panelWidth(width),height:727},deviceScaleFactor:2}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));await page.goto(url);await seed(page,theme);
 const measured=await layout(page);
 assert.equal(measured.bars.length,6);assert.equal(measured.headings,1);
 assert.match(measured.heading,/\[1:0\.1\].*正文/u);
 assert.deepEqual(measured.bars.map(b=>[b.quote,b.listOwner]),[[false,false],[false,false],[false,false],[false,false],[false,true],[true,false]]);
 const rgb='rgb('+reference.colors[theme].slice(1).match(/../g).map(n=>parseInt(n,16)).join(', ')+')';
 for(const [i,bar] of measured.bars.entries()){
  near(bar.x,reference.centers[i][0],'rule x');near(bar.y,reference.centers[i][1],'rule y');
  near(bar.w,reference.widths[width][i],'rule width');near(bar.h,reference.rowHeight,'empty paragraph');
  assert.equal(bar.stroke,reference.stroke);assert.equal(bar.color,rgb);
 }
 const paragraph=measured.rows.filter(row=>row.label!=='三横线上'&&row.label!=='正文');
 for(const [i,row] of paragraph.entries()){
  near(row.x,reference.afterBaselines[i][0],row.label+' x');near(row.baseline,reference.afterBaselines[i][1],row.label+' baseline');
 }
 for(const [key,copy] of Object.entries(measured.sel)){
  assert.equal(copy.handled,true);assert.equal(copy.text,reference.selection[key]);
 }
 if(process.env.TEXEED_THEMATIC_SCREENSHOTS){
  await page.locator('#rules blockquote').scrollIntoViewIfNeeded();
  await page.screenshot({path:path.join(process.env.TEXEED_THEMATIC_SCREENSHOTS,theme+'-'+width+'.png')});
 }
 assert.deepEqual(errors,[]);
 assert.equal(await page.evaluate(()=>current().draft),'保留草稿');
 assert.equal(await page.evaluate(()=>current().turns[0].answer),fixture);
 await page.close();return {theme,width,...measured};
}
async function measure(page){
 await page.setViewportSize({width:876,height:727});
 const start=await page.evaluate(()=>({ms:performance.now(),heap:performance.memory.usedJSHeapSize}));
 await seed(page,'dark');
 const entry=await page.evaluate(t=>{document.querySelector('#rules .passage-body > p').getBoundingClientRect();return performance.now()-t;},start.ms);
 const ready=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  return performance.now()-t;
 },start.ms);
 const resize=await page.evaluate(()=>performance.now());await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({entry,ready,resize,start})=>{
  document.querySelector('#rules .passage-body > p').getBoundingClientRect();const sync=performance.now()-resize;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const port=document.querySelector('#reader').getBoundingClientRect(),nodes=[...document.querySelectorAll('#rules button,#rules a,[role="scrollbar"]')];
  const controls=nodes.filter(el=>{const r=el.getBoundingClientRect();return r.width&&r.top<port.bottom&&r.bottom>port.top;}).length;
  return {entry,ready,resizeSync:sync,resizeReady:performance.now()-resize,controls,netHeapBytes:performance.memory.usedJSHeapSize-start.heap};
 },{entry,ready,resize,start});
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  const baseline=process.env.TEXEED_THEMATIC_BASELINE;
  if(!baseline){
   const cases=[];for(const theme of ['dark','light'])for(const width of widths)cases.push(await verify(browser,theme,width));
   console.log(JSON.stringify(cases));
  } else {
   const old=await browser.newPage(),current=await browser.newPage(),pairs=[];
   await old.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');await current.goto(url);
   for(let i=0;i<8;i++){
    const order=i%2?[['candidate',current],['before',old]]:[['before',old],['candidate',current]],pair={};
    for(const [name,page] of order)pair[name]=await measure(page);
    if(i)pairs.push(pair);
   }
   fs.writeFileSync(process.env.TEXEED_THEMATIC_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
