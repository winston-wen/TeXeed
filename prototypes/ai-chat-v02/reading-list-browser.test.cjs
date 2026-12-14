'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
// Historical KUMA window fixtures include 22 DIP outside AiPanel.
const panelWidth=windowWidth=>windowWidth-22;
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const reference=require('../../tests/performance-baselines/macos-ai-reading-lists-20261207/kuma.json');
const fixture=fs.readFileSync(path.join(__dirname,'../../tests/TeXeed.Mac.Tests/ai_reading_list_native/fixture.md'),'utf8').trimEnd();
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const widths=[876,450];

async function seed(page,theme){
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;
  const c=current();c.draft='保留草稿';
  c.turns=[{id:'lists',question:'核对列表',answer,sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}

async function layout(page){
 return page.evaluate(()=>{
  const answer=document.querySelector('#lists .answer'),root=answer.querySelector('.passage-body>p').getBoundingClientRect();
  const coords=r=>[r.x-root.x+5,r.y-root.y,r.width,r.height], bounds=el=>coords(el.getBoundingClientRect());
  const list=[...answer.querySelectorAll('ul,ol')], items=[...answer.querySelectorAll('li')];
  const canvas=document.createElement('canvas').getContext('2d');
  const markers=items.map(el=>{
   const text=document.createTreeWalker(el,NodeFilter.SHOW_TEXT).nextNode();
   const range=document.createRange();range.setStart(text,0);range.setEnd(text,1);
   const style=getComputedStyle(el),pseudo=getComputedStyle(el,'::before'),box=bounds(el),first=bounds(range);
   canvas.font=style.fontSize+' '+style.fontFamily;
   const label=el.dataset.listLabel,m=label&&canvas.measureText(label);
   const left=m?box[0]+box[2]-parseFloat(pseudo.right)-m.width-m.actualBoundingBoxLeft:box[0]+parseFloat(pseudo.left);
   const right=m?box[0]+box[2]-parseFloat(pseudo.right)-m.width+m.actualBoundingBoxRight:left+parseFloat(pseudo.width);
   return {label:label||'',box,left,right,baseline:first[1]+canvas.measureText(text.textContent[0]).fontBoundingBoxAscent,
     start:first[0],color:pseudo.color,top:pseudo.top,height:pseudo.height};
  });
  const longRange=document.createRange();longRange.selectNodeContents(items[1].querySelector('span'));
  const continuation=[...longRange.getClientRects()].map(coords);
  const code=answer.querySelector('li code'),codeStyle=getComputedStyle(code);
  return {lists:list.map(bounds),markers,continuation,code:{font:codeStyle.fontFamily,size:codeStyle.fontSize}};
 });
}
function near(a,b,label,tolerance=.06){assert(Math.abs(a-b)<tolerance,label+': '+a+' != '+b);}
async function copy(page,from,to){
 return page.evaluate(({from,to})=>{
  const items=document.querySelectorAll('#lists .answer li'),r=document.createRange(),first=items[from].querySelector('.list-ink'),last=items[to].querySelector('.list-ink');
  r.setStart(first,0);r.setEnd(last,last.childNodes.length);
  const sel=window.getSelection();sel.removeAllRanges();sel.addRange(r);
  // Exercise the app's actual copy handler without changing the test host clipboard.
  const clipboardData=new DataTransfer(),event=new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData});
  first.dispatchEvent(event);
  return {text:clipboardData.getData('text/plain'),handled:event.defaultPrevented};
 },{from,to});
}
async function verify(browser,theme,width){
 const page=await browser.newPage({viewport:{width:panelWidth(width),height:727},deviceScaleFactor:2}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));await page.goto(url);await seed(page,theme);
 const measured=await layout(page);
 assert.equal(measured.lists.length,5);
 measured.lists.forEach((block,index)=>block.forEach((v,i)=>near(v,reference.frames[width][index][i],index+'/'+i)));
 const color='rgb('+reference.colors[theme].slice(1).match(/../g).map(x=>parseInt(x,16)).join(', ')+')';
 const labels=['','','','1.','2.','9.','10.','','','11.','1.','2.'],lefts=[32,32,32,32,32,41,41,68,68,41,68,68];
 assert.equal(measured.markers.length,labels.length);
 for(const [index,marker] of measured.markers.entries()){
  assert.equal(marker.color,color);assert.equal(marker.label,labels[index]);
  near(marker.start,lefts[index],'item start');
  near(marker.baseline,reference.baselines[width].items[index],'item baseline');
  if(marker.label)near(marker.start-marker.right,reference.periodRightGap,'period to text');
  else {
   near(marker.left-marker.start,reference.bulletLeftRelativeToText,'bullet x');
   near(marker.right-marker.left,reference.bulletSize,'bullet width');
   near(parseFloat(marker.height),reference.bulletSize,'bullet height');
   near(parseFloat(marker.top)+parseFloat(marker.height)/2-(marker.baseline-marker.box[1]),-reference.bulletCenterAboveBaseline,'bullet center');
  }
 }
 assert.equal(measured.continuation.length,reference.longItemLines[width]);
 for(const line of measured.continuation)near(line[0],32,'continued text x');
 assert.match(measured.code.font,/Cascadia/);assert.equal(measured.code.size,'14px');
 const bullets=await copy(page,0,2),numbered=await copy(page,5,11);
 assert.equal(bullets.handled&&numbered.handled,true);
 assert.equal(bullets.text,reference.selection.selectedBullets);
 assert.equal(numbered.text,reference.selection.selectedNumbered);
 if(process.env.TEXEED_LIST_SCREENSHOTS){
  await page.locator('#lists ol[start="9"]').scrollIntoViewIfNeeded();
  await page.screenshot({path:path.join(process.env.TEXEED_LIST_SCREENSHOTS,theme+'-'+width+'.png')});
 }
 assert.deepEqual(errors,[]);
 assert.equal(await page.evaluate(()=>current().draft),'保留草稿');
 assert.equal(await page.evaluate(()=>current().turns[0].answer),fixture);
 await page.close();return {theme,width,...measured,selection:{bullets:bullets.text,numbered:numbered.text}};
}
async function measure(page){
 await page.setViewportSize({width:876,height:727});
 const start=await page.evaluate(()=>({ms:performance.now(),heap:performance.memory.usedJSHeapSize}));
 await seed(page,'dark');
 const entry=await page.evaluate(t=>{document.querySelector('#lists li').getBoundingClientRect();return performance.now()-t;},start.ms);
 const ready=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  return performance.now()-t;
 },start.ms);
 const resize=await page.evaluate(()=>performance.now());await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({entry,ready,resize,start})=>{
  document.querySelector('#lists li').getBoundingClientRect();const sync=performance.now()-resize;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const port=document.querySelector('#reader').getBoundingClientRect(),nodes=[...document.querySelectorAll('#lists button,#lists a,[role="scrollbar"]')];
  const controls=nodes.filter(el=>{const r=el.getBoundingClientRect();return r.width&&r.top<port.bottom&&r.bottom>port.top;}).length;
  return {entry,ready,resizeSync:sync,resizeReady:performance.now()-resize,controls,netHeapBytes:performance.memory.usedJSHeapSize-start.heap};
 },{entry,ready,resize,start});
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  const baseline=process.env.TEXEED_LIST_BASELINE;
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
   fs.writeFileSync(process.env.TEXEED_LIST_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
