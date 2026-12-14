'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
// Historical KUMA window fixtures include 22 DIP outside AiPanel.
const panelWidth=windowWidth=>windowWidth-22;
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const fixture=require('../../tests/TeXeed.Mac.Tests/ai_reading_lexical_native/fixture.json');
const kuma=require('../../tests/performance-baselines/macos-ai-reading-lexical-20261207/kuma.json');
const prototype=path.join(__dirname,'index.html');

async function open(browser,filename){
 const page=await browser.newPage({viewport:{width:876,height:727},deviceScaleFactor:2});
 await page.goto(pathToFileURL(filename).href+'?test=1');
 return page;
}
async function seed(page,theme,answer=fixture){
 return page.evaluate(({theme,answer})=>{
  document.documentElement.dataset.theme=theme;
  const chat=current();chat.draft='保留未发送草稿';
  chat.turns=[{id:'lexical',question:'校对源文',answer,sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:03Z',incomplete:false}];
  renderConversation();
 },{theme,answer});
}
function read(page){
 return page.evaluate(()=>{
  const answer=document.querySelector('#lexical .answer');
  const paragraphs=[...answer.querySelectorAll('.passage:not([hidden]) .passage-body>p')];
  const groups=paragraphs.map(p=>{
   const lines=new Map();
   for(const node of sourceTextNodes(p)){
    const range=document.createRange();
    for(let i=0;i<node.length;i++){
     range.setStart(node,i);range.setEnd(node,i+1);const r=range.getBoundingClientRect();
     const key=Math.round(r.top*10)/10;
     lines.set(key,(lines.get(key)||'')+node.nodeValue[i]);
    }
   }
   return [...lines].map(([y,text])=>({y,text}));
  });
  const links=[...answer.querySelectorAll('p a')].map(a=>({text:a.textContent,title:a.title,href:a.getAttribute('href')}));
  const first=sourceTextNodes(paragraphs[0])[0],last=sourceTextNodes(paragraphs.at(-1)).at(-1);
  const selection=window.getSelection(),range=document.createRange();
  range.setStart(first,0);range.setEnd(last,last.length);selection.removeAllRanges();selection.addRange(range);
  const clipboardData=new DataTransfer(),copy=new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData});
  first.parentElement.dispatchEvent(copy);
  return {groups,links,copy:clipboardData.getData('text/plain'),handled:copy.defaultPrevented,
          original:current().turns[0].answer,draft:current().draft,
          formula:[...answer.querySelectorAll('.math[data-display="true"]')].map(m=>m.dataset.tex)};
 });
}
async function measure(page){
 await page.setViewportSize({width:876,height:727});
 const before=await page.evaluate(()=>({time:performance.now(),heap:performance.memory.usedJSHeapSize}));
 await seed(page,'dark');
 const sync=await page.evaluate(t=>{document.querySelector('#lexical .answer').getBoundingClientRect();return performance.now()-t;},before.time);
 const loaded=await page.evaluate(async t=>{
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));return performance.now()-t;
 },before.time);
 const start=await page.evaluate(()=>performance.now());
 await page.setViewportSize({width:450,height:727});
 return page.evaluate(async ({start,sync,loaded,before})=>{
  const answer=document.querySelector('#lexical .answer');
  answer.getBoundingClientRect();
  const synchronousResize=performance.now()-start;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const bounds=document.querySelector('#reader').getBoundingClientRect();
  return {sync,loaded,synchronousResize,settledResize:performance.now()-start,netHeapBytes:performance.memory.usedJSHeapSize-before.heap,
          visibleControls:[...answer.querySelectorAll('a,button,input')].filter(el=>{
           const r=el.getBoundingClientRect();return r.width>0&&r.bottom>bounds.top&&r.top<bounds.bottom;
          }).length};
 },{start,sync,loaded,before});
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  if(process.env.TEXEED_LEXICAL_BASELINE){
   const old=await open(browser,path.resolve(process.env.TEXEED_LEXICAL_BASELINE)),current=await open(browser,prototype),pairs=[];
   for(let i=0;i<8;i++){
    const order=i%2?[['candidate',current],['before',old]]:[['before',old],['candidate',current]],pair={};
    for(const [name,page] of order)pair[name]=await measure(page);
    if(i)pairs.push(pair);
   }
   fs.writeFileSync(process.env.TEXEED_LEXICAL_REPORT,JSON.stringify({pairs},null,2)+'\n');return;
  }
  const captures=[];
  for(const theme of ['dark','light']){
   const page=await open(browser,prototype),errors=[];
   page.on('pageerror',e=>errors.push(e.message));
   await seed(page,theme);
   await page.evaluate(()=>document.fonts.ready);
   for(const width of [876,450]){
    await page.setViewportSize({width:panelWidth(width),height:727});
    const actual=await read(page),expected=kuma.themes[theme][width];
    assert.equal(actual.handled,true);
    assert.equal(actual.copy,kuma.copy.all);
    assert.deepEqual(actual.links.map(({text,title})=>({text,title})),expected.links.map(({text,title})=>({text,title})));
    assert.deepEqual(actual.formula,['方括号']);
    assert.equal(actual.draft,'保留未发送草稿');assert.equal(actual.original,fixture);
    assert.deepEqual(actual.groups.map(group=>group.map(row=>row.text)),
                     expected.groups.map(group=>group.map(row=>row.text)));
    for(const group of actual.groups)for(let i=1;i<group.length;i++)assert(Math.abs(group[i].y-group[i-1].y-28.125)<.13);
    captures.push({theme,width,...actual});
   }
   const corrected=fixture.replaceAll('\\"样本提示\\"','"样本提示"');
   await seed(page,theme,corrected);
   const valid=await read(page);
   assert.deepEqual(valid.links.find(link=>link.text==='有效引用'),{text:'有效引用',title:'https://example.invalid/ref',href:'https://example.invalid/ref'});
   assert(!valid.copy.includes('[fixture-link]:'),valid.copy);
   assert.deepEqual(errors,[]);
   await page.close();
  }
  console.log(JSON.stringify(captures));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
