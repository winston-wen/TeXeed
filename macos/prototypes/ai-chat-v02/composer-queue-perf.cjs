'use strict';
const fs=require('node:fs');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const [old,output]=process.argv.slice(2);
(async()=>{
 const browser=await chromium.launch({args:['--enable-precise-memory-info'],ignoreDefaultArgs:['--hide-scrollbars']});
 try {
  async function sample(file){
   const page=await browser.newPage({viewport:{width:860,height:727},deviceScaleFactor:2});
   try{
    await page.goto(pathToFileURL(file).href+'?preview=visual&test=1');
    return await page.evaluate(async()=>{
     await document.fonts.ready;
     const dock=document.getElementById('composer-follow-ups'),report={};
     const messages=Array.from({length:12},(_,i)=>({id:'q'+i,prompt:i===1?'长消息 alpha 123 '.repeat(12):'第 '+(i+1)+' 条消息',
       state:i===2?'dispatching':'pending',kind:i===2?'steer':'queue',entryCount:i===1?2:0}));
     const frame=()=>new Promise(resolve=>requestAnimationFrame(resolve));
     async function measure(name,action){
      const bytes=performance.memory.usedJSHeapSize,start=performance.now();
      action();
      dock.getBoundingClientRect();
      const dispatchMs=performance.now()-start;
      await frame();await frame();
      const box=dock.getBoundingClientRect(),list=dock.querySelector('.composer-queue-list'),clip=list.getBoundingClientRect();
      const controls=[...dock.querySelectorAll('button,textarea')].filter(n=>{
       const r=n.getBoundingClientRect(),viewport=list.contains(n)?clip:box;return r.height&&r.top<viewport.bottom&&r.bottom>viewport.top;
      }).length;
      report[name]={dispatchMs,settledMs:performance.now()-start,heapDelta:performance.memory.usedJSHeapSize-bytes,controls};
     }
     current().prototypeQueuePaused=true;
     await measure('show',()=>{current().prototypeFollowUps=messages.slice(0,3);renderComposerFollowUps();});
     await measure('light',()=>document.documentElement.dataset.theme='light');
     await measure('edit',()=>dock.querySelector('[data-action=edit]').click());
     dock.querySelector('.composer-queue-edit button').click();
     await measure('overflow',()=>{current().prototypeFollowUps=messages;renderComposerFollowUps();});
     await measure('wheel',()=>dock.querySelector('.composer-queue-list').dispatchEvent(
       new WheelEvent('wheel',{deltaY:1,deltaMode:1,cancelable:true})));
     return report;
    });
   }finally{await page.close();}
  }
  const pairs=[];
  for(let i=0;i<8;i++){
   const pair={};
   for(const name of i%2?['before','after']:['after','before'])pair[name]=await sample(name==='before'?old:path.join(__dirname,'index.html'));
   if(i)pairs.push(pair);
  }
  fs.writeFileSync(output,JSON.stringify({browser:browser.version(),pairs},null,2)+'\n');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
