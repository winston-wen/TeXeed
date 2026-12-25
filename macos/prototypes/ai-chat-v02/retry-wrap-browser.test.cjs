'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:876,height:777}});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const c=current(),turn={id:'stop',question:'问题',sentAt:'2026-12-07T00:59:00+08:00',incomplete:true,endReason:'user',endedAt:'2026-12-07T01:00:00+08:00',answer:'',segments:[]};
   c.turns=[turn];c.draft='下一条草稿';renderTurns();
  });
  await page.evaluate(()=>document.fonts.ready);
  const footer=page.locator('#stop-divider');
  await footer.locator('.retry-turn').focus();
  for(const width of [350,349,287,286,260,230,210,876]){
   await page.setViewportSize({width,height:777});
   await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
   const info=await footer.evaluate(node=>{
    const top=node.getBoundingClientRect().y;
    const box=el=>{const r=el.getBoundingClientRect();return [r.x,r.y-top,r.width,r.height]};
    const stamp=node.querySelector('.reply-stamp');
    const rows={},walk=document.createTreeWalker(stamp,NodeFilter.SHOW_TEXT);
    while(walk.nextNode()){
     const s=walk.currentNode,r=new Range();
     for(let i=0;i<s.length;i++){r.setStart(s,i);r.setEnd(s,i+1);const y=Math.round(r.getBoundingClientRect().top-top);rows[y]=(rows[y]||'')+s.data[i];}
    }
    return [[node,...['.answer-time','.reply-stamp','.retry-turn','.answer-divider'].map(q=>node.querySelector(q))].map(box),Object.values(rows)];
   });
   const [frames,lines]=info;
   const height=width>=287?26.5:53, row=width>=350?26.5:height+16.9;
   const stamp=width>=287?212.68:width===286?199.68:width===260?173.68:109.46;
   const expected=[[56,0,width-74,row+17],[56,0,width-74,row],[56,0,stamp,height],
    [width>=350?280.68:68,width>=350?4.8:height,50.79,16.9],[56,row+16,width-74,1]];
   frames.forEach((box,i)=>box.forEach((v,j)=>assert.ok(Math.abs(v-expected[i][j])<.06,JSON.stringify(info))));
   if(width<287)assert.equal(lines[1],width===286?'止':width===260?'户中止':'01:00:00 用户中止');
   assert.ok(await footer.locator('.retry-turn').evaluate(b=>b===document.activeElement));
  }
  const retry=footer.locator('.retry-turn');
  await page.keyboard.press('Shift+Tab');
  assert.ok(await footer.evaluate(b=>b===document.activeElement));
  await page.keyboard.press('Tab');
  assert.ok(await retry.evaluate(b=>b===document.activeElement));
  // Suppress the real retry so that the same control can be observed through each input.
  await retry.evaluate(b=>{
   window.activations=0;
   b.addEventListener('click',e=>{e.stopImmediatePropagation();e.preventDefault();activations++},true);
  });
  await page.keyboard.press('Space');
  assert.equal(await page.evaluate(()=>activations),0);
  await page.keyboard.down('Space');
  await page.keyboard.down('Space');
  assert.equal(await page.evaluate(()=>activations),0);
  await page.keyboard.up('Space');
  assert.equal(await page.evaluate(()=>activations),0);
  await page.keyboard.down('Space');
  await footer.focus();
  await page.keyboard.up('Space');
  assert.equal(await page.evaluate(()=>activations),0);
  assert.ok(await retry.isVisible());
  await retry.press('Enter');
  assert.equal(await page.evaluate(()=>activations),1);
  await retry.hover();
  const appearance=()=>retry.evaluate(b=>{
   const style=getComputedStyle(b);return [style.color,style.backgroundColor,style.opacity];
  });
  assert.deepEqual(await appearance(),['rgb(216, 192, 155)','rgb(75, 66, 66)','1']);
  await page.mouse.down();
  assert.deepEqual(await appearance(),['rgb(216, 192, 155)','rgb(75, 66, 66)','0.7']);
  await page.mouse.up();
  assert.equal(await page.evaluate(()=>current().draft),'下一条草稿');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1});
