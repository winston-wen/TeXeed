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
   const paragraphs=Array.from({length:200},(_,i)=>'阅读段落 '+String(i+1).padStart(3,'0'));
   paragraphs.splice(26,4,'前**粗体**后 `foo_bar.txt` 测$x^2$试 end','Hello **bold** word `a+b` tail','$x^2$后文','前文$x^2$');
   const answer=paragraphs.join('\n\n');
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
  const boxes=await page.locator('#long-turn .answer p code').evaluateAll(nodes=>nodes.map(code=>{
   const b=code.getBoundingClientRect(),p=code.closest('p').getBoundingClientRect();
   return [b.width,b.height,b.top-p.top,p.height];
  }));
  const expectedBoxes=[[98.9671,28.125,-.4641,28.125],[33.3405,28.125,3.2625,28.125]];
  assert.equal(boxes.length,expectedBoxes.length);
  boxes.forEach((box,i)=>box.forEach((x,j)=>assert.ok(Math.abs(x-expectedBoxes[i][j])<.2,box)));
  const trace=[];
  await moveTo(1000);
  async function press(line,index,clickCount,fraction=.5){
   await page.evaluate(()=>getSelection().removeAllRanges());
   const [x,y]=await page.locator('#long-turn .answer p').nth(line-1).evaluate((p,[index,fraction])=>{
    if(typeof index==='string'){
     const code=p.querySelector('code'),box=code.getBoundingClientRect();
     const style=getComputedStyle(code);
     const x=index==='left'?box.left+parseFloat(style.paddingLeft)*fraction:
       box.right-parseFloat(style.paddingRight)*(1-fraction);
     return [x,box.top+box.height/2];
    }
    const walker=document.createTreeWalker(p,NodeFilter.SHOW_TEXT|NodeFilter.SHOW_ELEMENT);
    while(walker.nextNode()){
     const n=walker.currentNode;
     if(n.nodeType===1){
      if(!n.matches('.math'))continue;
      if(index--===0){
       const b=n.getBoundingClientRect();
       return [b.left+b.width*fraction,b.top+b.height/2];
      }
     }else if(!n.parentElement.closest('.math')){
      if(index<n.length){
       const range=document.createRange();
       range.setStart(n,index);range.setEnd(n,index+1);
       const b=range.getBoundingClientRect();
       return [b.left+b.width*(fraction===.5 ? .25 : fraction),b.top+b.height/2];
      }
      index-=n.length;
     }
    }
    throw Error('missing glyph');
   },[index,fraction]);
   await page.mouse.click(x,y,{clickCount});
   await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))));
   trace.push(await area.evaluate(t=>{
    const s=getSelection(),data=new DataTransfer();
    t.dispatchEvent(new ClipboardEvent('copy',{bubbles:true,cancelable:true,clipboardData:data}));
    const isFormulaCaret=s.isCollapsed&&s.anchorNode?.nodeType===Node.TEXT_NODE;
    const side=isFormulaCaret&&s.anchorOffset===s.anchorNode.length&&s.anchorNode.nextSibling?.matches?.('.math')?'before':
      isFormulaCaret&&s.anchorOffset===0&&s.anchorNode.previousSibling?.matches?.('.math')?'after':null;
    const fragment=s.rangeCount?s.getRangeAt(0).cloneContents():document.createDocumentFragment();
    fragment.querySelectorAll('.math').forEach(el=>el.replaceWith(' '));
    return [fragment.textContent,data.getData('text/plain'),t.scrollTop,document.activeElement.matches('.answer'),side];
   }));
  }
  for(const n of [0,1,2,3,7,8,9,12,14,17,18,19,22])await press(27,n,2);
  await press(27,1,3);await press(27,18,3);
  for(const n of [7,16,17,18])await press(28,n,2);
  await press(28,17,3);await press(29,1,3);await press(30,0,3);
  for(const side of [.25,.75]){
   for(const n of [4,'left','right',16])await press(27,n,2,side);
   await press(27,18,1,side);await press(27,18,2,side);
  }
  const ref=require('../../tests/performance-baselines/macos-ai-reader-mixed-20261214/kuma.json');
  const expected=ref.selections.map(([para,start,end,copy])=>{
   const selected=ref.paragraphs[para-27].slice(start,end).replaceAll('\u2002','');
   return [selected,copy,1000,true,start===end?(start===20?'before':'after'):null];
  });
  assert.deepEqual(trace,expected);
  assert.equal(await page.locator('#composer').inputValue(),'原稿');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
