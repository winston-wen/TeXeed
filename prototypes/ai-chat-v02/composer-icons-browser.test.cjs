'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport:{width:876, height:777}});
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
    const icons = {
      'options-button':[5,5,14,14], 'composer-steer':[4.8,6,14.4,12],
      'composer-enqueue':[4.8,6.857143,14.4,10.285714],
      send:[6.685714,5.8,10.628572,12.4], stop:[7.5,7.5,9,9]
    };
    for (const light of [false,true]) {
      await page.evaluate(value => document.documentElement.dataset.theme=value?'light':'dark', light);
      for (const [id, expected] of Object.entries(icons)) {
        const button = page.locator('#'+id);
        await page.evaluate(id => {
          document.querySelector('#send').hidden=id==='stop';
          document.querySelector('#stop').hidden=id!=='stop';
          const b=document.getElementById(id);
          b.disabled=false;
          b.addEventListener('click',e=>{ e.stopImmediatePropagation(); e.preventDefault(); b.dataset.clicks=String(+b.dataset.clicks+1); },true);
          b.dataset.clicks='0';
        },id);
        await page.mouse.move(1,1);
        const {box,fg,bg}=await button.evaluate(b=>{
          const r=b.getBoundingClientRect(), g=b.querySelector('path,rect').getBoundingClientRect();
          const style=getComputedStyle(b);
          return {box:[g.x-r.x,g.y-r.y,g.width,g.height],fg:style.color,bg:style.backgroundColor};
        });
        assert.ok(box.every((n,i)=>Math.abs(n-expected[i])<0.03),id+' '+box);
        const output=id==='send'||id==='stop';
        assert.equal(fg,output?(light?'rgb(255, 255, 255)':'rgb(44, 37, 37)'):(light?'rgb(101, 109, 118)':'rgb(195, 183, 184)'));
        assert.equal(bg,output?(light?'rgb(9, 105, 218)':'rgb(201, 121, 140)'):'rgba(0, 0, 0, 0)');
        const opacity=()=>button.evaluate(b=>+getComputedStyle(b).opacity);
        assert.equal(await opacity(),1);
        await button.hover();
        assert.equal(await opacity(),0.8);
        await page.mouse.down();
        assert.equal(await opacity(),0.6);
        await page.mouse.up();
        await button.focus();
        await page.keyboard.down('Space');
        await page.keyboard.down('Space');
        assert.equal(await opacity(),0.6,id+JSON.stringify(await button.evaluate(b=>[b.matches(":active"),document.activeElement.id,b.dataset.clicks])));
        assert.equal(await button.getAttribute('data-clicks'),'1');
        await page.keyboard.up('Space');
        await page.keyboard.down('Enter');
        await page.keyboard.down('Enter');
        await page.keyboard.up('Enter');
        assert.equal(await button.getAttribute('data-clicks'),'4');
        await button.evaluate(b=>b.disabled=true);
        assert.equal(await opacity(),0.4);
      }
    }
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
