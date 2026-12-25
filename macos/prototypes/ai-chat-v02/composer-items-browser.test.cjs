'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
(async () => {
  const browser = await chromium.launch({
    headless:true,
    ...(process.env.TEXEED_BROWSER_PATH ? {executablePath: process.env.TEXEED_BROWSER_PATH} : {})
  });
  try {
    const page = await browser.newPage({ viewport:{width:900,height:700},deviceScaleFactor:2 });
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
    const focus = () => page.evaluate(() => document.activeElement.id || document.activeElement.tagName);
    const open = id => page.locator('#'+id).evaluate(node=>node.matches(':popover-open'));
    const inspect = (id, anchor, done, title) => page.evaluate(([id,anchor,done,title])=>{
      const box = id=>document.getElementById(id).getBoundingClientRect();
      const popup = box(id), a=box(anchor), ca=box(done);
      const t = title && box(title);
      return { width:popup.width, height:popup.height, x:popup.x, anchorX:a.x, offset:popup.bottom-a.y,
        done:[ca.x-popup.x,ca.y-popup.y,ca.width,ca.height],
        title:t ? [t.x-popup.x,t.y-popup.y,t.width,t.height] : null };
    },[id,anchor,done,title]);
    const closeEnough = (a,b) => assert(Math.abs(a-b)<0.08,`${a} != ${b}`);
    await page.locator('#composer').fill('保留未发送草稿');
    await page.locator('#entries-button').click();
    assert.equal(await focus(),'entries-button');
    let geometry=await inspect('entries-dialog','entries-button','close-entries',null);
    closeEnough(geometry.height,59.29);
    assert.equal(geometry.width,480);
    assert.equal(geometry.x,geometry.anchorX);
    closeEnough(geometry.offset,0);
    await page.keyboard.press('Escape');
    assert.equal(await open('entries-dialog'),true);
    assert.equal(await focus(),'entries-button');
    await page.locator('#composer').click({position:{x:5,y:40}});
    assert.equal(await open('entries-dialog'),false);
    assert.equal(await focus(),'composer');
    await page.locator('#attachments-button').click();
    assert.equal(await focus(),'attachments-button');
    geometry=await inspect('attachments-dialog','attachments-button','close-attachments','attachments-heading');
    closeEnough(geometry.height,82.58);
    closeEnough(geometry.done[0],410);
    closeEnough(geometry.done[1],13);
    closeEnough(geometry.title[0],13);
    closeEnough(geometry.title[1],46.29);
    const done=page.locator('#close-attachments');
    await done.hover();
    for (const [theme,panel,edge,ink,hover] of [
      ['light','234, 238, 242','216, 222, 228','31, 35, 40','221, 244, 255'],
      ['dark','64, 56, 56','91, 83, 83','255, 241, 243','75, 66, 66']
    ]) {
      const colors=await done.evaluate((button,theme)=>{
        document.documentElement.dataset.theme=theme;
        const surface=getComputedStyle(button.closest('.composer-items')), style=getComputedStyle(button);
        return [surface.backgroundColor,surface.borderTopColor,style.color,style.backgroundColor,style.borderRadius];
      },theme);
      assert.deepEqual(colors,[...[panel,edge,ink,hover].map(value=>'rgb('+value+')'),'4px']);
      assert.equal(await focus(),'attachments-button');
    }
    await page.keyboard.press('Escape');
    assert.equal(await open('attachments-dialog'),true);
    assert.equal(await focus(),'attachments-button');
    await page.setViewportSize({width:368,height:700});
    await page.waitForFunction(()=>document.getElementById('attachments-dialog').getBoundingClientRect().width===344);
    await page.locator('#close-attachments').click();
    assert.equal(await open('attachments-dialog'),false);
    assert.equal(await focus(),'BODY');
    await page.locator('#entries-button').click();
    await page.locator('#entries-button').click();
    assert.equal(await open('entries-dialog'),false);
    assert.equal(await focus(),'entries-button');
    await page.locator('#entries-button').click();
    await page.locator('#attachments-button').click();
    assert.equal(await focus(),'attachments-button');
    assert.equal(await open('entries-dialog'),true);
    assert.equal(await open('attachments-dialog'),false);
    await page.locator('#attachments-button').click();
    assert.equal(await open('entries-dialog'),false);
    assert.equal(await open('attachments-dialog'),true);
    assert.equal(await page.locator('#composer').inputValue(),'保留未发送草稿');
    assert.deepEqual(errors,[]);
    console.log('PASS owned attachment/reference geometry; opening, Escape, outside click, Done, resize, toggle and draft');
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1});
