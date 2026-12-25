'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport:{width:876,height:727}});
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
    await page.evaluate(async()=>{
      await document.fonts.ready;
      document.getElementById('composer-workspace').textContent='个人账户';
      document.getElementById('context-usage').textContent='6.6%';
      for(const id of ['entries-button','attachments-button']){
        const button=document.getElementById(id);
        button.onclick=()=>button.dataset.hits=String(Number(button.dataset.hits||0)+1);
      }
    });
    for(const light of [false,true]){
      await page.evaluate(light=>document.documentElement.dataset.theme=light?'light':'dark',light);
      for(const id of ['permission','entries-button','attachments-button','context-usage','composer-workspace','model','effort']){
        const control=page.locator('#'+id);
        const get=()=>control.evaluate(el=>{
          const s=getComputedStyle(el);
          return {ink:s.color,bg:s.backgroundColor,alpha:+s.opacity,radius:parseFloat(s.borderRadius),cursor:s.cursor,
                  padding:parseFloat(s.paddingLeft),border:parseFloat(s.borderLeftWidth),height:el.getBoundingClientRect().height};
        });
        const badge=id.endsWith('-button'), label=id==='context-usage'||id==='composer-workspace';
        await page.mouse.move(1,1);
        const state=await get();
        assert.equal(state.ink,light?'rgb(101, 109, 118)':'rgb(195, 183, 184)',id);
        assert.equal(state.bg,'rgba(0, 0, 0, 0)');
        assert.equal(state.border,0);
        if(label){
          assert.ok(Math.abs(state.height-(id==='context-usage'?14.63:17.29))<0.05,JSON.stringify(state));
          continue;
        }
        assert.deepEqual([state.height,state.radius,state.padding,state.cursor],[24,badge?4:5,badge?5:8,badge?'pointer':'default']);
        await control.hover();
        const hover=await get();
        assert.equal(hover.ink,state.ink);
        assert.equal(hover.bg,light?'rgb(221, 244, 255)':'rgb(75, 66, 66)');
        if(badge){
          await control.evaluate(el=>el.dataset.hits='0');
          await control.focus();
          await page.keyboard.down('Space');
          await page.keyboard.down('Space');
          assert.equal((await get()).alpha,0.7);
          assert.equal(await control.getAttribute('data-hits'),'0');
          await page.keyboard.up('Space');
          await page.keyboard.down('Enter');
          await page.keyboard.down('Enter');
          await page.keyboard.up('Enter');
          assert.equal(await control.getAttribute('data-hits'),'3');
        }
        await control.evaluate(el=>el.disabled=true);
        assert.equal((await get()).alpha,badge?0.4:0.45);
        await control.evaluate(el=>el.disabled=false);
      }
    }
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
