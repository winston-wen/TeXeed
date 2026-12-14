'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const reference=require('../../tests/performance-baselines/macos-ai-reading-20261214/inline.json');
const fixture=require('../../tests/TeXeed.Mac.Tests/ai_reading_inline_markup_native/fixture.json');
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const widths=[876,450];

async function seed(page,theme){
 await page.evaluate(({answer,theme})=>{
  document.documentElement.dataset.theme=theme;
  const c=current();c.draft='保留草稿';
  c.turns=[{id:'markup',question:'核对行文字形',answer,sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{answer:fixture,theme});
 await page.evaluate(()=>document.fonts.ready);
}

async function layout(page){
 return page.evaluate(()=>{
   const answer=document.querySelector('#markup .answer'),origin=answer.querySelector('.passage-body>p').getBoundingClientRect();
   const texts=[...sourceTextNodes(answer)],ctx=document.createElement('canvas').getContext('2d');
   const bounds=(r)=>[r.x-origin.x+5,r.y-origin.y,r.width,r.height];
   const markers=[...answer.querySelectorAll('.passage-body :is(em,strong,s,a,.math)')].map(el=>{
    const rects=[...el.getClientRects()].map(bounds),css=getComputedStyle(el),text=sourceTextNodes(el)[0];
    const glyph=document.createRange();
    if(text?.nodeValue.length){glyph.setStart(text,0);glyph.setEnd(text,1);}
    ctx.font=css.fontSize+' '+css.fontFamily;const metric=ctx.measureText(text?.nodeValue?.[0]||'A');
    return {kind:el.tagName,text:el.dataset.tex||el.textContent,rects,formula:el.classList.contains('math'),
            baseline:text?bounds(glyph.getBoundingClientRect())[1]+metric.fontBoundingBoxAscent:null,
            ascent:metric.fontBoundingBoxAscent,background:css.backgroundColor,style:css.fontStyle,
            weight:css.fontWeight,color:css.color,decoration:css.textDecorationLine,strike:css.backgroundPosition+'/'+css.backgroundSize};
   });
   const before=texts.find(t=>t.nodeValue.includes('甲 Aa')),after=texts.find(t=>t.nodeValue.includes('终点 END。'));
   const range=document.createRange();range.setStart(before,before.nodeValue.indexOf('甲 Aa'));range.setEnd(after,after.nodeValue.indexOf('终点 END。')+'终点 END。'.length);
   const sel=window.getSelection();sel.removeAllRanges();sel.addRange(range);
   const clipboardData=new DataTransfer(),copy=new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData});
   before.parentElement.dispatchEvent(copy);
   const selection=clipboardData.getData('text/plain');
   const p=[...answer.querySelectorAll('.passage-body>p')].map(el=>{
    const t=sourceTextNodes(el)[0],r=document.createRange();r.setStart(t,0);r.setEnd(t,1);
    const css=getComputedStyle(el);ctx.font=css.fontSize+' '+css.fontFamily;
    return {t:t.nodeValue,baseline:bounds(r.getBoundingClientRect())[1]+ctx.measureText(t.nodeValue[0]).fontBoundingBoxAscent};
   });
   return {markers,p,selection,handled:copy.defaultPrevented};
  });
}
function near(a,b,label,tolerance=.075){assert(Math.abs(a-b)<tolerance,label+': '+a+' != '+b);}
async function verify(browser,theme,width){
 const page=await browser.newPage({viewport:{width,height:727},deviceScaleFactor:2}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));await page.goto(url);await seed(page,theme);
 const measured=await layout(page);
 const color=key=>'rgb('+reference.themes[theme][key].slice(1).match(/../g).map(x=>parseInt(x,16)).join(', ')+')';
 assert.deepEqual(measured.markers.map(m=>m.kind),['EM','EM','STRONG','STRONG','S','S','EM','STRONG','STRONG','EM','A','SPAN','STRONG']);
 measured.p.forEach((p,i)=>near(p.baseline,reference.baselines[width][i],'body baseline'));
 for(const m of measured.markers){
  assert.equal(m.color,color(m.kind==='STRONG'?'emphasis':m.kind==='A'?'link':'ink'));
  assert.equal(m.weight,'400');
  if(m.kind==='EM')assert.match(m.style,/^oblique 18\.(?:75|77)deg$/u);
  if(m.kind==='A')assert.equal(m.decoration,'underline');
  if(m.kind==='S'){
   const numbers=m.strike.match(/(-?[.0-9]+)px/g).map(parseFloat);
   near(m.ascent-(numbers[1]+numbers[2]/2),reference.strike.aboveBaseline,'strike center');
   near(numbers[2],reference.strike.height,'stroke height');
  }
 }
 const strikes=measured.markers.filter(m=>m.kind==='S').flatMap(m=>m.rects.map(r=>[r[0],r[0]+r[2],r[1]+m.ascent]));
 assert.equal(strikes.length,reference.strike.fragments[width].length);
 strikes.forEach((x,i)=>x.forEach((v,j)=>near(v,reference.strike.fragments[width][i][j],'strike box')));
 assert.equal(measured.handled,true);
 assert.equal(measured.selection,reference.selection);
 assert.equal(await page.evaluate(()=>current().draft),'保留草稿');
 assert.equal(await page.evaluate(()=>current().turns[0].answer),fixture);
 assert.deepEqual(errors,[]);
 await page.close();return {theme,width,...measured};
}
async function measure(page){
 await page.setViewportSize({width:876,height:727});
 const start=await page.evaluate(()=>({ms:performance.now(),heap:performance.memory.usedJSHeapSize}));
 await seed(page,'dark');
 const entry=await page.evaluate(t=>{document.querySelector('#markup .passage-body > p').getBoundingClientRect();return performance.now()-t;},start.ms);
 const ready=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  return performance.now()-t;
 },start.ms);
 const resize=await page.evaluate(()=>performance.now());await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({entry,ready,resize,start})=>{
  document.querySelector('#markup .passage-body > p').getBoundingClientRect();const sync=performance.now()-resize;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const port=document.querySelector('#reader').getBoundingClientRect(),nodes=[...document.querySelectorAll('#markup button,#markup a,[role="scrollbar"]')];
  const controls=nodes.filter(el=>{const r=el.getBoundingClientRect();return r.width&&r.top<port.bottom&&r.bottom>port.top;}).length;
  return {entry,ready,resizeSync:sync,resizeReady:performance.now()-resize,controls,netHeapBytes:performance.memory.usedJSHeapSize-start.heap};
 },{entry,ready,resize,start});
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  const baseline=process.env.TEXEED_INLINE_MARKUP_BASELINE;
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
   fs.writeFileSync(process.env.TEXEED_INLINE_MARKUP_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
