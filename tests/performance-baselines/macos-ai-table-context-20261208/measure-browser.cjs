'use strict';
const fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {execFileSync}=require('node:child_process');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const root=path.resolve(__dirname,'../../..');
const prototype='prototypes/ai-chat-v02',baseline='f6bc9a7d';
const output=path.resolve(process.argv[2]||'artifacts/ai-table-context-browser');
fs.mkdirSync(output,{recursive:true});
const snapshot=fs.mkdtempSync(path.join(output,'before-'));
const archive=execFileSync('git',['archive',baseline,prototype],{cwd:root,maxBuffer:64*1024*1024});
execFileSync('tar',['xf','-'],{cwd:snapshot,input:archive});
const fixture=fs.readFileSync(path.join(root,'tests/TeXeed.Mac.Tests/ai_formula_table_native/fixture.md'),'utf8').trim();
function bytes(node){return node.selfSize+node.children.reduce((sum,child)=>sum+bytes(child),0);}
(async()=>{
 const browser=await chromium.launch({headless:true});
 try{
  const variants={};
  for(const [name,folder] of Object.entries({baseline:snapshot,candidate:root})){
   const page=await browser.newPage({viewport:{width:480,height:720}});
   await page.goto(pathToFileURL(path.join(folder,prototype,'index.html')).href+'?test=1');
   await page.evaluate(answer=>{
    current().turns=[{id:'table-compare',question:'系数数组',answer,segments:[]}];
    renderConversation();
   },fixture);
   await page.evaluate(()=>document.fonts.ready);
   variants[name]=[page,await page.context().newCDPSession(page)];
  }
  async function trial(name){
   const [page,cdp]=variants[name];
   await cdp.send('HeapProfiler.startSampling',{samplingInterval:1024,includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
   const start=performance.now();let menuControls=0;
   for(const test of ['plain','inside','outside','formula']){
    const point=await page.evaluate(test=>{
     const wrap=document.querySelector('#table-compare .table-wrap'),table=wrap.querySelector('table');
     const selection=getSelection();selection.removeAllRanges();$('composer').focus({preventScroll:true});
     if(test==='formula'){
      wrap.scrollLeft=wrap.scrollWidth;
      const b=table.querySelector('thead th:last-child .math').getBoundingClientRect();
      return [b.x+b.width/2,b.y+b.height/2];
     }
     wrap.scrollLeft=90;
     const cell=table.querySelector('tbody td:nth-child(2)'),node=cell.firstChild,range=document.createRange();
     if(test==='inside'||test==='outside'){
      range.setStart(node,0);range.setEnd(node,5);selection.addRange(range.cloneRange());
     }
     const index=test==='outside'?6:1;
     range.setStart(node,index);range.setEnd(node,index+1);
     const box=range.getBoundingClientRect();
     return [box.x+box.width/2,box.y+box.height/2];
    },test);
    await page.mouse.move(...point);
    await page.mouse.down({button:'right'});
    await page.mouse.up({button:'right'});
    const menu=page.locator('#answer-menu');
    if(await menu.isVisible()){
     menuControls=Math.max(menuControls,await menu.getByRole('menuitem').count());
     await menu.getByRole('menuitem').first().hover();
     await page.keyboard.press('Escape');
    }
    await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
   }
   const elapsed=performance.now()-start;
   const {profile}=await cdp.send('HeapProfiler.stopSampling');
   return {elapsed,menuControls,sampledBytes:bytes(profile.head)};
  }
  const pairs=[];
  for(let i=0;i<8;i++){
   const order=i%2?['candidate','baseline']:['baseline','candidate'],samples={};
   for(const name of order)samples[name]=await trial(name);
   if(i)pairs.push(samples);
  }
  fs.writeFileSync(path.join(output,'browser-paired.json'),JSON.stringify({baseline,browser:browser.version(),pairs},null,2)+'\n');
  console.log('PASS',pairs.length,'paired browser menu measurements');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
