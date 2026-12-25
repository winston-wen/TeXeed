'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs');
const {pathToFileURL}=require('node:url'),{resolve}=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const [baseline,candidate,output]=process.argv.slice(2);
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 const viewport={width:876,height:727};
 async function makePage(index){
   const page=await browser.newPage({viewport});
   await page.goto(pathToFileURL(resolve(index)).href+'?test=1');
   return {page,cdp:await page.context().newCDPSession(page)};
 }
 async function measure({page,cdp}){
   await page.evaluate(()=>{
     state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
     const c=current(),sentAt='2026-12-05T02:00:00Z';
     c.entries=[];c.draft='保留下一条问题草稿';
     c.turns=[
      {id:'earlier',question:'原题',answer:'',segments:[],sentAt},
      {id:'later',question:'另一个后来问题',answer:Array.from({length:32},(_,i)=>'后来问题的第 '+i+' 段。').join('\n\n'),segments:[],sentAt,answeredAt:sentAt}
     ];
     const reply=Array.from({length:28},(_,i)=>'原轮续答的第 '+(i+1)+' 段。').join('\n\n');
     turnDecision.wait(c.turns[0],{id:'viewport-check',question:'要继续吗？',options:['继续阅读'],results:[reply],draft:'继续阅读'});
     renderConversation();persist();
   });
   await page.waitForFunction(()=>!restoring);
   await page.locator('#earlier [data-decision-action=confirm]').click();
   const paragraph=page.getByText('后来问题的第 18 段。',{exact:true});
   await paragraph.evaluate(el=>el.scrollIntoView({block:'center'}));
   const origin=(await paragraph.boundingBox()).y;
   const rect=await page.locator('#reader').boundingBox();
   await page.mouse.move(rect.x+rect.width/2,rect.y+rect.height/2);
   await page.mouse.wheel(0,57);
   await page.waitForFunction(y=>Array.from(document.querySelectorAll('#later p')).some(el=>
      el.textContent==='后来问题的第 18 段。'&&el.getBoundingClientRect().y<y-30),origin);
   await cdp.send('HeapProfiler.collectGarbage');
   await cdp.send('HeapProfiler.startSampling',{samplingInterval:1024,includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
   const before=(await paragraph.boundingBox()).y;
   await page.evaluate(()=>{
     const original=renderTurns;
     renderTurns=function(...args){
       const start=performance.now();
       original(...args);
       window.continuationRender={start,renderMs:performance.now()-start};
       renderTurns=original;
     };
   });
   await page.getByText('原轮续答的第 28 段。',{exact:true}).waitFor();
   const sample=await page.evaluate(async()=>{
     await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
     const reader=$('reader'),view=reader.getBoundingClientRect(),{start,renderMs}=window.continuationRender;
     const visibleControls=[...reader.querySelectorAll('input,textarea,select,button,[role=button]')].filter(el=>{
       const r=el.getBoundingClientRect();return r.height>0&&r.width>0&&r.bottom>view.top&&r.top<view.bottom;
     }).length;
     return {renderMs,settledMs:performance.now()-start,visibleControls,focusStable:document.activeElement.classList.contains('app')};
   });
   const {profile}=await cdp.send('HeapProfiler.stopSampling');
   const after=(await paragraph.boundingBox()).y;
   return {...sample,before,after,drift:after-before,sampledBytes:profile.samples.reduce((sum,r)=>sum+r.size,0)};
 }
 try{
   const variants=[['baseline',await makePage(baseline)],['current',await makePage(candidate)]],pairs=[];
   for(let i=0;i<9;i++){
     const pair={};
     for(const [label,page] of i%2?[...variants].reverse():variants)pair[label]=await measure(page);
     assert.equal(pair.current.focusStable,true);
     assert(Math.abs(pair.current.drift)<.5,JSON.stringify(pair));
     if(i>=2)pairs.push(pair);
   }
   fs.writeFileSync(output,JSON.stringify({chromium:browser.version(),viewport,pairs},null,2)+'\n');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
