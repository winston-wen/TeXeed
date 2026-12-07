'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const baseline=process.argv[2];
if(!baseline)throw Error('Pass the prior prototype index.html');
const paths={before:baseline,after:path.join(__dirname,'index.html')};
const median=a=>[...a].sort((x,y)=>x-y)[Math.floor(a.length/2)];

(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 const cases=['rename','bookmark','delete'];
 try{
  async function run(rev,scenario){
    const page=await browser.newPage({viewport:{width:1400,height:890},colorScheme:'dark'});
    try{
      const cdp=await page.context().newCDPSession(page);
      await cdp.send('Performance.enable');
      await page.goto(pathToFileURL(path.resolve(paths[rev])).href+'?test=1');
      const selector=await page.evaluate(async scenario=>{
        await document.fonts.ready;
        if(scenario==='delete'){
          $('ai-settings').click();return '#workspace-delete-dialog';
        }
        const c=current(),text='标签选取样本：Alpha beta gamma delta epsilon zeta eta theta。';
        c.turns=[{id:'prompt-perf',question:'测试题',sentAt:'2026-11-03T08:00:00Z',answeredAt:'2026-11-03T08:01:00Z',answer:text,sections:{}}];
        renderTurns();
        if(scenario==='bookmark'){
          const node=document.createTreeWalker(document.querySelector('#prompt-perf .answer .passage'),NodeFilter.SHOW_TEXT).nextNode();
          const range=document.createRange();range.selectNodeContents(node);
          const selection=getSelection();selection.removeAllRanges();selection.addRange(range);
          const rect=range.getClientRects()[0];
          node.parentElement.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:rect.left+4,clientY:rect.top+rect.height/2}));
        }
        return '#'+scenario+'-dialog';
      },scenario);
      async function heap(){
        await cdp.send('HeapProfiler.collectGarbage');
        return (await cdp.send('Performance.getMetrics')).metrics.find(m=>m.name==='JSHeapUsedSize').value;
      }
      const before=await heap();
      const data=await page.evaluate(async ({scenario,selector})=>{
        const begin=performance.now();
        if(scenario==='delete')document.querySelector('[data-id="team"][data-action="remove"]').click();
        else if(scenario==='rename')document.querySelector('.tab-label').dispatchEvent(new MouseEvent('dblclick',{bubbles:true,cancelable:true}));
        else $('bookmark-selection').click();
        const dialog=document.querySelector(selector), rect=dialog.getBoundingClientRect();
        const sync=performance.now()-begin;
        await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
        return {sync,settled:performance.now()-begin,open:dialog.open,width:rect.width,
                visibleControls:[...dialog.querySelectorAll('input,button')].filter(node=>node.getClientRects().length).length};
      },{scenario,selector});
      assert.equal(data.open,true,scenario);
      return {...data,liveHeap:(await heap())-before};
    } finally {await page.close();}
  }
  const output={};
  for(const scenario of cases){
    const samples=[];
    for(let pair=-1;pair<7;pair++){
      const sample={};
      for(const rev of (pair%2===0?['before','after']:['after','before']))sample[rev]=await run(rev,scenario);
      if(pair>=0)samples.push(sample);
    }
    const delta=Object.fromEntries(['sync','settled','liveHeap','visibleControls'].map(key=>[key,median(samples.map(s=>s.after[key]-s.before[key]))]));
    output[scenario]={samples,delta};
  }
  console.log(JSON.stringify(output,null,2));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
