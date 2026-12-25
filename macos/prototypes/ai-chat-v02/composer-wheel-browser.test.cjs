'use strict';
const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
  const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page=await browser.newPage({viewport:{width:900,height:727},deviceScaleFactor:2});
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
    await page.evaluate(()=>{
      const c=current();
      c.entries=Array.from({length:12},(_,i)=>({id:'source'+i,number:i+1,title:'main.tex',question:'批注',
        sources:[{file:'main.tex',text:'示例文字\n'.repeat(60)}],selected:true}));
      c.prototypeAttachments=Array.from({length:12},(_,i)=>({name:'file'+i+'.tex',size:6}));
      persist();
    });
    await page.reload();
    for(const id of ['entries','attachments']){
      await page.locator('#'+id+'-button').click();
      const list=page.locator('#'+id+'-dialog .entries-scroll');
      const sample=await list.evaluate(async list=>{
        const frame=()=>new Promise(resolve=>requestAnimationFrame(resolve));
        const tick=dy=>list.dispatchEvent(new WheelEvent('wheel',{deltaY:dy,bubbles:true,cancelable:true}));
        const results=[list.scrollTop];
        for(const dy of [120,120,-120,-120,240,-120]){
          tick(dy);await frame();results.push(list.scrollTop);
        }
        tick(120);tick(120);await frame();results.push(list.scrollTop);
        return [results,document.activeElement.id,tick(3.5)];
      });
      assert.deepEqual(sample,[[0,48,96,48,0,48,0,48],id+'-button',true]);
      if(id==='entries'){
        await list.evaluate(el=>{el.scrollTop=0;});
        await page.locator('.entry-context-preview').first().click();
        const thumb=await page.locator('.reference-original').first().evaluate(el=>{
          const style=getComputedStyle(el,'::-webkit-scrollbar-thumb');
          return [style.minHeight,style.borderRadius,getComputedStyle(el,'::-webkit-scrollbar').width];
        });
        assert.deepEqual(thumb,['24px','2px','14px']);
        const source=page.locator('.reference-original').first();
        await source.focus();
        await source.evaluate(n=>{n.scrollTop=304;n.closest('.entries-scroll').scrollTop=48;});
        for(const [key,y] of [['PageDown',304],['Home',304],['Control+End',304],['Control+PageDown',430],['Control+PageUp',304],['Control+PageUp',178]]){
          await page.keyboard.press(key);
          assert.deepEqual(await source.evaluate(n=>[n.scrollTop,n.closest('.entries-scroll').scrollTop,n===document.activeElement]),[y,48,true]);
        }
        const nested=await page.locator('.reference-original').first().evaluate(async el=>{
          const outer=el.closest('.entries-scroll'), offsets=[];
          outer.scrollTop=55;
          el.scrollTop=el.scrollHeight-el.clientHeight-10;
          for(const dy of [120,120,-120]){
            el.dispatchEvent(new WheelEvent('wheel',{deltaY:dy,bubbles:true,cancelable:true}));
            await new Promise(resolve=>requestAnimationFrame(resolve));
            offsets.push([el.scrollHeight-el.clientHeight-el.scrollTop,outer.scrollTop]);
          }
          return offsets;
        });
        assert.deepEqual(nested,[[0,55],[0,103],[48,103]]);
        const railColor=()=>source.evaluate(el=>getComputedStyle(el,'::-webkit-scrollbar-thumb').backgroundColor);
        await page.waitForTimeout(290);
        assert.equal(await railColor(),'rgba(249, 204, 108, 0.75)');
        await source.evaluate(el=>el.scrollTop-=48);
        await page.waitForTimeout(300);
        assert.equal(await railColor(),'rgba(249, 204, 108, 0.75)');
        await page.waitForTimeout(280);
        assert.equal(await railColor(),'rgba(249, 204, 108, 0.35)');
      }
      await list.evaluate((el,y)=>{el.scrollTop=y;},id==='entries'?96:48);
      await page.locator('#'+id+'-button').click();
    }
    for(const [id,y] of [['entries',96],['attachments',48],['entries',144],['attachments',96]]){
      await page.locator('#'+id+'-button').click();
      const list=page.locator('#'+id+'-dialog .entries-scroll');
      assert.equal(await list.evaluate(el=>el.scrollTop),y,id);
      await list.evaluate(el=>{el.scrollTop+=48;});
      await page.locator('#close-'+id).press('Enter');
      assert.equal(await list.isVisible(),false);
    }
    console.log('PASS composer list wheel steps, reversal, focus and nested boundary');
  } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
