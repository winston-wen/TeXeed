'use strict';

const fs=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const [before,output,samples='7']=process.argv.slice(2);
const variants={before,after:path.join(__dirname,'index.html')};
const median=values=>values.sort((a,b)=>a-b)[Math.floor(values.length/2)];

(async()=>{
 const browser=await chromium.launch({headless:true,args:['--enable-precise-memory-info'],
  ...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 async function read(file){
  const page=await browser.newPage({viewport:{width:820,height:720},deviceScaleFactor:2});
  try{
   await page.goto(pathToFileURL(file).href+'?preview=visual&test=1');
   await page.evaluate(()=>document.fonts.ready);
   return await page.evaluate(async()=>{
    const reader=document.querySelector('#reader');
    const fixture=document.createElement('div');
    fixture.className='answer';
    fixture.style.width='510px';
    reader.replaceChildren(fixture);
    const corpus = Array.from({length:160},(_,i)=>`${i+1} 中英混排 Ag0，💬 🗨️ 👩🏽‍💻 😀 🇨🇳 ©️ 把字形和结论放在同一行。\n`);
    const phases={};
    for(const phase of ['cold','warm']){
     const heap=performance.memory.usedJSHeapSize,start=performance.now();
     fixture.replaceChildren(...corpus.map(s=>{
      const p=document.createElement('p');
      p.textContent=s;
      return p;
     }));
     const rect=reader.getBoundingClientRect();
     const visible=[...fixture.children].filter(node=>{
      const box=node.getBoundingClientRect();return box.top<rect.bottom&&box.bottom>rect.top;
     }).length;
     const layoutMs=performance.now()-start;
     await document.fonts.ready;
     await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
     phases[phase]={layoutMs,settledMs:performance.now()-start,liveBytes:performance.memory.usedJSHeapSize-heap,
      visible,controls:fixture.querySelectorAll('button,a,input,textarea').length};
    }
    return phases;
   });
  }finally{await page.close();}
 }
 try{
  const pairs=[];
  for(let i=0;i<=Number(samples);i++){
   const pair={};
   for(const side of i%2?['before','after']:['after','before'])pair[side]=await read(variants[side]);
   if(i)pairs.push(pair);
  }
  const pairedMedians={};
  for(const phase of ['cold','warm']){
   pairedMedians[phase]={};
   for(const metric of Object.keys(pairs[0].before[phase]))pairedMedians[phase][metric]=median(
    pairs.map(pair=>pair.after[phase][metric]-pair.before[phase][metric]));
  }
  fs.writeFileSync(output,JSON.stringify({browser:browser.version(),paragraphs:160,viewport:[820,720],
    contentWidth:510,warmupPairs:1,settleAnimationFrames:2,pairedMedians,pairs},null,2)+'\n');
  console.log(pairedMedians);
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
