'use strict';
const {writeFile}=require('node:fs/promises');
const {resolve}=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const [before,after,output]=process.argv.slice(2);
 const browser=await chromium.launch({headless:true});
 const result={browser:browser.version(),viewport:{width:1000,height:820},warmupPairs:1,pairs:[]};
 try{
  for(let index=0;index<=7;index++){
   const pair={};
   const variants=[['before',before],['after',after]];
   for(const [name,directory] of index%2?variants.reverse():variants){
    const page=await browser.newPage({viewport:result.viewport});
    const cdp=await page.context().newCDPSession(page);
    await page.goto(pathToFileURL(resolve(directory,'index.html')).href+'?preview=visual&test=1');
    await page.evaluate(async()=>{
     await document.fonts.ready;
     const conversation=current();
     conversation.turns=[{id:'before',question:'提问',answer:'回答标记',sections:{}},
      {id:'tail',question:'补充',answer:Array.from({length:30},(_,i)=>'尾段 '+i).join('\n\n'),sections:{}}];
     conversation.bookmarks=Array.from({length:8},(_,i)=>({
      id:'tag-'+i,name:'标签 '+i,turn:'before',block:'before-p0',scope:'block',quote:'回答标记',offset:0
     }));
     renderTurns();$('composer').focus();
    });
    await cdp.send('HeapProfiler.collectGarbage');
    const heapStart=(await cdp.send('Runtime.getHeapUsage')).usedSize;
    const measurement=await page.evaluate(async()=>{
     const keyboard=target=>target.dispatchEvent(new KeyboardEvent('keydown',{key:'g',metaKey:true,bubbles:true,cancelable:true}));
     const run=async(target)=>{
      const start=performance.now();
      keyboard(target);
      document.querySelector('#bookmark-panel').getBoundingClientRect();
      const syncMs=performance.now()-start;
      await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
      return {syncMs,settledMs:performance.now()-start};
     };
     const visibleControls=()=>{
      const panel=$('bookmark-panel');
      const clip=panel.getBoundingClientRect();
      return [...panel.querySelectorAll('button,input,select')].filter(node=>{
       const scrollParent=node.closest('#bookmark-list')||panel;
       const limits=scrollParent===panel?clip:scrollParent.getBoundingClientRect();
       const bounds=node.getBoundingClientRect();
       return node.checkVisibility()&&bounds.left<innerWidth&&bounds.top<limits.bottom&&bounds.bottom>limits.top;
      }).length;
     };
     const open=await run($('composer')),openControls=visibleControls(),search=$('bookmark-search');
     search.value='标签 3';search.dispatchEvent(new Event('input',{bubbles:true}));
     const reopen=await run(search);
     return {open,reopen,openControls,reopenControls:visibleControls(),query:search.value};
    });
    await cdp.send('HeapProfiler.collectGarbage');
    measurement.netJsHeap=(await cdp.send('Runtime.getHeapUsage')).usedSize-heapStart;
    pair[name]=measurement;
    await page.close();
   }
   if(index)result.pairs.push(pair);
  }
  await writeFile(output,JSON.stringify(result,null,2)+'\n');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
