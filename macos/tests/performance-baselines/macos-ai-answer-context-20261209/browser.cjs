'use strict';
const {writeFile}=require('node:fs/promises');
const {resolve}=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const [before,after,output]=process.argv.slice(2);
 const browser=await chromium.launch({headless:true});
 const result={browser:browser.version(),viewport:{width:1000,height:800},warmupPairs:1,pairs:[]};
 try{
  for(let index=0;index<=7;index++){
   const pair={},variants=[['before',before],['after',after]];
   for(const [name,directory] of index%2?variants.reverse():variants){
    const page=await browser.newPage({viewport:result.viewport});
    const cdp=await page.context().newCDPSession(page);
    await page.goto(pathToFileURL(resolve(directory,'index.html')).href+'?test=1');
    await page.evaluate(async()=>{
     await document.fonts.ready;
     current().turns=[{id:'context-fixture',question:'当前问题',answer:'第一段包含旧选区。\n\n第二段用来打开右键菜单。\n\n# 标题 $x^2$',segments:[]}];
     renderConversation();$('reader').focus({preventScroll:true});
     await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
    });
    await cdp.send('HeapProfiler.collectGarbage');
    const heapStart=(await cdp.send('Runtime.getHeapUsage')).usedSize;
    pair[name]=await page.evaluate(async()=>{
     const first=$('context-fixture-p0').querySelector('p').firstChild;
     const second=$('context-fixture-p1').querySelector('p');
     const box=second.getBoundingClientRect(),selection=getSelection(),menu=$('answer-menu');
     const event={button:0,ctrlKey:true,bubbles:true,cancelable:true,clientX:box.left+30,clientY:box.top+box.height/2};
     if(document.elementFromPoint(event.clientX,event.clientY)!==second)throw Error('pointer misses the second paragraph');
     const range=document.createRange();
     range.setStart(first,0);range.setEnd(first,5);selection.removeAllRanges();selection.addRange(range);
     const start=performance.now();
     second.dispatchEvent(new MouseEvent('mousedown',event));
     const pressMs=performance.now()-start;
     const keptCaret=selection.anchorNode===first&&selection.anchorOffset===0&&selection.isCollapsed;
     second.dispatchEvent(new MouseEvent('mouseup',event));
     const visibleCommands=[...menu.querySelectorAll('button')].filter(node=>node.checkVisibility()).length;
     const menuMs=performance.now()-start;
     if(visibleCommands!==8)throw Error('menu missing or wrong command count');
     await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
     const settledMs=performance.now()-start;
     closePopups();
     return {keptCaret,pressMs,menuMs,settledMs,visibleCommands};
    });
    await cdp.send('HeapProfiler.collectGarbage');
    pair[name].netJsHeap=(await cdp.send('Runtime.getHeapUsage')).usedSize-heapStart;
    await page.close();
   }
   if(index)result.pairs.push(pair);
  }
  await writeFile(output,JSON.stringify(result,null,2)+'\n');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
