'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,ignoreDefaultArgs:['--hide-scrollbars'],
  ...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:876,height:670}});
  page.setDefaultTimeout(5000);
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  const reader=page.locator('#reader');
  await page.evaluate(()=>{
    const c=current();c.draft='轮流操作滚动条时保留草稿';
    const source='## 测试宽公式\n\n$$'+Array.from({length:60},(_,i)=>'x_{'+(i+1)+'}').join('+')+'$$\n\n';
    c.turns=[{id:'rails-paint',question:'这里是提问',answer:source+('这里是逐段滚动的正文。\n\n').repeat(170),segments:[]}];
    renderConversation();
  });
  await page.waitForFunction(()=>!restoring);
  const bar=await reader.evaluate(el=>el.offsetWidth-el.clientWidth);
  assert.equal(bar,14);
  await reader.evaluate(el=>el.scrollTop=0);
  await page.waitForFunction(()=>!document.querySelector('#reader').classList.contains('scroll-active'));
  const r=await reader.boundingBox(), x=Math.floor(r.x+r.width-7), y=Math.floor(r.y+9);
  async function sample(x0,y0) {
    const screenshot=await page.screenshot({clip:{x:x0,y:y0,width:1,height:1}});
    return page.evaluate(async data=>{
      const image=new Image();image.src='data:image/png;base64,'+data;await image.decode();
      const canvas=document.createElement('canvas');canvas.width=canvas.height=1;
      const drawing=canvas.getContext('2d');drawing.drawImage(image,0,0);
      return Array.from(drawing.getImageData(0,0,1,1).data.slice(0,3));
    },screenshot.toString('base64'));
  }
  function match(actual,expected,label){assert.ok(actual.every((n,i)=>Math.abs(n-expected[i])<=2),label+': '+actual+' vs '+expected);}
  const idle=await sample(x,y),track=await sample(x,Math.floor(r.y+r.height-15));
  match(idle,[118,98,65],'dark idle');match(track,[49,42,42],'dark track');
  await page.mouse.move(x,y);
  const hover=await sample(x,y);match(hover,[161,140,106],'dark hover');
  const thumb=await page.locator('.reading-vertical-rail > i').boundingBox();
  await page.mouse.move(x,thumb.y+thumb.height/2);
  await page.mouse.down();
  await page.mouse.move(x,thumb.y+thumb.height/2+35,{steps:4});
  await page.mouse.up();
  assert.ok(await reader.evaluate(el=>el.scrollTop)>35,'dragging the edge thumb scrolls the reading area');
  await reader.evaluate(el=>el.scrollTop=0);
  await page.waitForFunction(()=>!document.querySelector('#reader').classList.contains('scroll-active'));
  await page.mouse.move(r.x+r.width/2,r.y+20);
  await page.mouse.wheel(0,48);
  await page.waitForFunction(()=>document.querySelector('#reader').classList.contains('scroll-active'));
  const active=await sample(x,y);match(active,[199,164,92],'dark active');
  await page.waitForFunction(()=>!document.querySelector('#reader').classList.contains('scroll-active'));
  await reader.evaluate(el=>el.scrollTop=0);
  await page.waitForFunction(()=>!document.querySelector('#reader').classList.contains('scroll-active'));
  await page.mouse.click(x,Math.floor(r.y+r.height-14));
  const one=await reader.evaluate(el=>[el.scrollTop,el.clientHeight]);
  assert.equal(one[0],one[1],'click moves exactly one viewport');
  await reader.evaluate(el=>el.scrollTop=0);
  await page.mouse.down();await page.waitForTimeout(710);await page.mouse.up();
  const held=await reader.evaluate(el=>el.scrollTop);
  assert.ok(held>=2*one[1],'hold repeats the same viewport step');
  const maximum=await reader.evaluate(el=>el.scrollHeight-el.clientHeight);
  assert.ok(held%one[1]===0||held===maximum,'holding repeats whole pages until clamped');
  await reader.evaluate(el=>el.scrollTop=0);
  await page.waitForFunction(()=>!document.querySelector('#reader').classList.contains('scroll-active'));
  const formula=page.locator('#rails-paint .equation > .math');
  const horizontal=formula.locator('.reading-horizontal-rail');
  assert.equal((await horizontal.boundingBox()).height,12);
  const previous=await reader.evaluate(el=>el.scrollTop);
  await formula.evaluate(el=>{
    el.dispatchEvent(new WheelEvent('wheel',{bubbles:true,cancelable:true,deltaMode:1,deltaY:1,shiftKey:true}));
  });
  assert.equal(await formula.evaluate(el=>el.scrollLeft),48);
  await page.waitForFunction(()=>document.querySelector('#rails-paint .equation > .math').classList.contains('scroll-active'));
  assert.equal(await reader.evaluate(el=>el.scrollTop),previous);
  assert.equal(await reader.evaluate(el=>el.classList.contains('scroll-active')),false,'horizontal movement must not highlight outer rail');
  await page.evaluate(()=>{document.documentElement.dataset.theme='light';});
  await reader.evaluate(el=>el.scrollTop=0);
  await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  await page.waitForFunction(()=>document.querySelector('#reader').scrollTop===0&&!document.querySelector('#reader').classList.contains('scroll-active'));
  const lightBox=await reader.boundingBox();
  const lx=Math.floor(lightBox.x+lightBox.width-7),ly=Math.floor(lightBox.y+9);
  const light=await sample(lx,ly);match(light,[51,130,223],'light idle');
  await page.mouse.move(r.x+r.width/2,r.y+20);await page.mouse.wheel(0,48);
  await page.waitForFunction(()=>document.querySelector('#reader').classList.contains('scroll-active'));
  const lightActive=await sample(lx,ly);match(lightActive,[108,164,230],'light active');
  await page.evaluate(()=>{current().turns=[];renderConversation();});
  await page.waitForFunction(()=>!restoring);
  assert.equal(await reader.evaluate(el=>el.scrollHeight),await reader.evaluate(el=>el.clientHeight));
  assert.equal(await reader.evaluate(el=>el.offsetWidth-el.clientWidth),14);
  const short=await reader.boundingBox();
  match(await sample(Math.floor(short.x+short.width-7),Math.floor(short.y+short.height-15)),[245,247,248],'short conversation track only');
  assert.equal(await page.locator('#composer').inputValue(),'轮流操作滚动条时保留草稿');
  console.log(JSON.stringify({idle,track,hover,active,light,lightActive,page:one[0],held,horizontal:12}));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
