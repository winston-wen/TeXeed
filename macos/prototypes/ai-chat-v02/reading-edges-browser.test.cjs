'use strict';
const assert=require('node:assert/strict');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch();
 try{
  const page=await browser.newPage({viewport:{width:876,height:727}});
  await page.addInitScript(()=>{
   const answer=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0')).join('\n\n');
   const c={id:'reader-keys',title:'阅读',permission:'只读',draft:'原稿',entries:[],next:1,
    turns:[{id:'long-turn',question:'核对阅读',answer,segments:[],incomplete:false}]};
   localStorage.setItem('texeed-ai-baseline-v02-test',JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
  });
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  const area=page.locator('#reader');
  await page.locator('#long-turn .answer p').first().waitFor();
  await page.evaluate(()=>document.fonts.ready);
  await page.waitForTimeout(400);
  async function moveTo(y){
   await area.evaluate((t,y)=>t.scrollTop=y,y);
   await page.waitForTimeout(40);
  }
  async function point(i,n){
   return page.locator('#long-turn .answer p').nth(i-1).evaluate((p,n)=>{
    const r=document.createRange();
    r.setStart(p.firstChild,n);r.setEnd(p.firstChild,n+1);
    const box=r.getBoundingClientRect();
    return [box.left+1,box.top+box.height/2];
   },n);
  }
  const trace=[];
  for(const group of ['caret','reverse','question','forward']){
   for(const prefix of ['Shift+','Control+Shift+']){
    for(const key of ['Home','End','PageUp','PageDown']){
     await page.evaluate(()=>getSelection().removeAllRanges());
     await moveTo(group==='question'?0:1000);
     if(group==='question')await page.locator('.question-text').click({position:{x:20,y:10}});
     else{
      const a=await point(27,1);
      if(group==='reverse'||group==='forward'){
       const b=await point(28,5);await page.mouse.move(...(group==='reverse'?b:a));await page.mouse.down();
       await page.mouse.move(...(group==='reverse'?a:b),{steps:5});await page.mouse.up();
      }else await page.mouse.click(...a);
     }
     await page.keyboard.press(prefix+key);
     await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
     const row=await area.evaluate(t=>{
      const s=getSelection(),ps=Array.from(t.querySelectorAll('.answer p'));
      function pos(node,n){
       if(!node)return null;
       if(node.nodeType===Node.TEXT_NODE&&node.data==='\n'&&n===1)return 'end';
       if(node.nodeType===1)return [node.className,n];
       return [ps.indexOf(node.parentElement.closest('p'))+1,n];
      }
      const end=pos(s.focusNode,s.focusOffset),clip=t.getBoundingClientRect();
      const r=document.createRange();
      if(end==='end'){
       const block=s.focusNode.parentElement.querySelector('p:last-of-type');
       r.setStart(block.lastChild,block.lastChild.length);r.collapse(true);
      }else if(s.focusNode){r.setStart(s.focusNode,s.focusOffset);r.collapse(true);}
      const box=r.getBoundingClientRect();
      const visible=box.top>=clip.top-1&&box.bottom<=clip.bottom+1;
      return [pos(s.anchorNode,s.anchorOffset),end,t.scrollTop,s.toString().length,document.activeElement.matches('.answer,.question'),visible];
     });
     trace.push(row);
    }
   }
  }
  const ref=require('../../tests/performance-baselines/macos-ai-reader-edges-20261214/kuma.json');
  const expected=[];
  for(const group of ['caret','reverse','question','forward']){
   const question=group==='question';
   const anchor=question?[0,1]:group==='reverse'?[28,5]:[27,1];
   const position=pos=>pos==='end'?(question?6:2000):Math.max(0,pos[0]-1)*10+pos[1];
   for(const [i,pos] of ref[group].entries()){
    const y=question?0:ref.offsets[i];
    const actualY=trace[expected.length][2];
    const top=y===1000||y===0?y:(y<1000?actualY<1000:actualY>1000)?actualY:null;
    const length=Math.abs(position(pos)-position(anchor));
    expected.push([anchor,pos,top,length,true,true]);
   }
  }
  assert.deepEqual(trace,expected);
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
