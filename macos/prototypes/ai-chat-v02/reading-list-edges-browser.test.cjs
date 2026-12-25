'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const reference=require('../../tests/performance-baselines/macos-ai-reading-list-edges-20261207/kuma.json');
const fixture=require('../../tests/TeXeed.Mac.Tests/ai_reading_list_edges_native/fixture.json');
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const widths=[876,450];

async function seed(page,theme){
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;
  DATA.sourceFiles['fixture.md']='首行\n第二行\n第三行';
  const c=current();c.draft='保留草稿';
  c.turns=[{id:'edges',question:'核对列表边界',answer,sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}

async function layout(page){
 return page.evaluate(()=>{
   const starts=['续行前','甲无尾空格','甲 lazy','乙双尾空格','乙 lazy','丙无尾空格','丙缩进续行','丁双尾空格','丁缩进续行','过渡到母项','母项第一段','母项第二段','子项 C1','子项 C2','下一母项','过渡到引用','引用开头','引中项 Q1','引中项 Q2','引用尾段','两类嵌套之间','列中母项','列中引用 L1','列中引用次段','恢复同级','参照'];
   const answer=document.querySelector('#edges .answer'),origin=answer.querySelector('.passage-body>p').getBoundingClientRect();
   const texts=[...sourceTextNodes(answer)],ctx=document.createElement('canvas').getContext('2d');
   const rows=starts.map(find=>{
    const part=texts.find(t=>t.nodeValue.includes(find)),a=part.nodeValue.indexOf(find),r=document.createRange();r.setStart(part,a);r.setEnd(part,a+1);
    const box=r.getBoundingClientRect(),css=getComputedStyle(part.parentElement);
    ctx.font=css.fontSize+' '+css.fontFamily;
    const ink=ctx.measureText(find[0]);
    return {label:find,x:box.x-origin.x+5,baseline:box.y-origin.y+ink.fontBoundingBoxAscent,
      inkX:box.x-origin.x+5-ink.actualBoundingBoxLeft,scope:part.parentElement.closest('.passage')?.id};
   });
   const sel={};
   const ranges=[['continuations','甲无尾空格','丁缩进续行 LD1。'],['parent-second-and-child','母项第一段','下一母项 S。'],
                 ['quote-containing-list','引用开头','引用尾段 Q3。'],['list-containing-quote','列中母项','恢复同级 L3。'],
                 ['link-and-inline-tex','参照','，继续读。']];
   for(const [key,first,last] of ranges){
    const a=texts.find(t=>t.nodeValue.includes(first)),b=texts.find(t=>t.nodeValue.includes(last));
    const range=document.createRange();range.setStart(a,a.nodeValue.indexOf(first));range.setEnd(b,b.nodeValue.indexOf(last)+last.length);
    const live=window.getSelection();live.removeAllRanges();live.addRange(range);
    const clipboardData=new DataTransfer(),event=new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData});
    a.parentElement.dispatchEvent(event);
    sel[key]={text:clipboardData.getData('text/plain'),handled:event.defaultPrevented};
   }
   const quotes=[...answer.querySelectorAll('blockquote')].map(el=>{const r=el.getBoundingClientRect(),s=getComputedStyle(el);return {frame:[r.x-origin.x+5,r.y-origin.y,parseFloat(s.borderLeftWidth),r.height],color:s.borderLeftColor};});
   const code=answer.querySelector('.file-link[data-file="fixture.md:3"]'),formula=answer.querySelector('.math[data-tex="x+1"]');
   return {rows,quotes,sel,breaks:answer.querySelectorAll('li br').length,
     blockIds:[...answer.querySelectorAll(':scope > .passage')].map(el=>el.id),
     code:code?.textContent,formula:formula?.textContent};
  });
}
function near(real,ref,message,tolerance=.065){assert(Math.abs(real-ref)<tolerance,message+': '+real+' != '+ref);}
async function verify(browser,theme,width){
 const page=await browser.newPage({viewport:{width,height:727},deviceScaleFactor:2}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));await page.goto(url);await seed(page,theme);
 const measured=await layout(page);
 assert.equal(measured.rows.length,reference.coords.length);
 for(const [i,row] of measured.rows.entries()){
  const [label,y,baseline,x,ink]=reference.coords[i];
  near(row.x,x,label+' edge');near(row.baseline,baseline,label+' baseline');near(row.inkX,ink,label+' ink edge',.13);
 }
 assert.equal(measured.quotes.length,2);
 measured.quotes.forEach((quote,i)=>{
  quote.frame.forEach((v,k)=>near(v,reference.quotes[i][k],'rule box'));
  assert.equal(quote.color,theme==='dark'?'rgb(249, 204, 108)':'rgb(9, 105, 218)');
 });
 for(const [key,copy] of Object.entries(measured.sel)){
  assert.equal(copy.handled,true); assert.equal(copy.text,reference.selection[key]);
 }
 assert.equal(measured.breaks,4);assert.equal(measured.code,'fixture.md:3');
 assert.match(measured.formula,/x\+1/);
 assert.deepEqual(measured.blockIds,Array.from({length:13},(_,i)=>'edges-p'+i));
 assert.equal(measured.rows[11].scope,'edges-p4');assert.equal(measured.rows[22].scope,'edges-p10');
 if(process.env.TEXEED_LIST_SCREENSHOTS){
  await page.locator('#edges blockquote').last().scrollIntoViewIfNeeded();
  await page.screenshot({path:path.join(process.env.TEXEED_LIST_SCREENSHOTS,theme+'-'+width+'.png')});
 }
 if(theme==='dark'&&width===876){
  const restored=await page.evaluate(()=>{
   const turn=current().turns[0],previous=turn.answerHtml.replace(/(LA0|LC0)<br>/g,'$1');
   turn.answerHtml=previous;renderConversation();
   const list=document.querySelector('#edges-p1 ol,#edges-p1 ul');
   return {breaks:list.querySelectorAll('br').length,untouched:turn.answerHtml===previous,paragraph:sourceText(list)};
  });
  assert.equal(restored.breaks,4);assert.equal(restored.untouched,true);
  assert.match(restored.paragraph,/LA0\n甲 lazy/);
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
 const entry=await page.evaluate(t=>{document.querySelector('#edges li').getBoundingClientRect();return performance.now()-t;},start.ms);
 const ready=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  return performance.now()-t;
 },start.ms);
 const resize=await page.evaluate(()=>performance.now());await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({entry,ready,resize,start})=>{
  document.querySelector('#edges li').getBoundingClientRect();const sync=performance.now()-resize;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const port=document.querySelector('#reader').getBoundingClientRect(),nodes=[...document.querySelectorAll('#edges button,#edges a,[role="scrollbar"]')];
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
